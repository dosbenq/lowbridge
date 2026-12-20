// Sketch snapping (PL-2): turn a rough hand-drawn polyline into a drivable route that stays near it.
//
// The sketch is resampled into anchors every `anchorSpacing_m` along its length (so a hairpin or a loop keeps its shape).
// The route is the cheapest path over directed road edges that
//   - uses only edges that lie entirely within `corridor_m` of the sketch,
//   - comes within `pass_m` of every anchor, in order (the stage of a state is the next anchor still to be passed), and
//   - keeps the next anchor to pass within `lag_m` of its position, so it cannot wander off and come back later.
// An edge d metres from the sketch costs length * (1 + (d / dev_m)^2): the route is pulled onto the line, and a longer way
// round costs its length. A U-turn onto the twin edge costs `uTurn_m` extra. Turn restrictions are the engine's (bansTurn).
// Because the stages force the anchors to be passed in order, a loop or an out-and-back spur is driven, not short-cut.
// If no path exists the corridor and pass radius are widened by `relax` and the search is repeated. Each attempt first runs
// a cheap walk over the corridor roads (no stages): when the roads connected to the start do not come within the pass radius of
// every anchor, the staged search cannot succeed and is skipped (a hard corridor can cut the network into pockets, e.g. a river
// whose bridge is further away than the corridor). The last attempt repeats the widest setting with a lag that allows the
// long detour to that bridge.
// PL-2b: the whole snap has a time limit (`timeLimit_s`) and each attempt a share of it (`attemptLimit_s`). An attempt that
// runs out of time is abandoned and the next, wider attempt is tried (a corridor too narrow for a river crossing or a hard
// pocket is a common cause of a long search). The search is A*: the heuristic is the exact cost of the same problem with the
// stage and turn rules dropped (a backward Dijkstra over the corridor roads), so it never overestimates; with `astar` off the
// search is the plain Dijkstra of PL-2 and finds a route of the same cost.
import Foundation

public struct SketchSnapParams {
    public var anchorSpacing_m = 500.0
    public var corridor_m = 1400.0       // an edge is usable only if all of it is within this of the sketch
    public var pass_m = 900.0            // the route must come within this of every anchor, in order
    public var lag_m = 2500.0            // the next anchor to pass is never further than pass_m + this from the route
    public var dev_m = 400.0             // cost weight: an edge d metres off costs length * (1 + (d / dev_m)^2)
    public var uTurn_m = 400.0           // extra cost of reversing onto the twin edge, in weighted metres
    public var timeLimit_s = 60.0        // wall-clock limit for the whole snap (index build excluded); 0 stops at the first check
    public var attemptLimit_s = 20.0     // limit for one attempt; the next, wider one starts when it runs out
    public var attemptMaxStates = Int.max  // cap on states expanded by one attempt (a clock-free limit, used by tests)
    public var astar = true              // false: plain Dijkstra, the PL-2 search
    public var relax: [Double] = [1, 1.15, 1.3, 1.5, 1.75, 2, 2.5, 3.5]  // corridor and pass multipliers tried in turn; then the widest again with a wide lag
    public init() {}
}

/// What one search at one relax level did (for diagnosing a failed or slow snap).
public struct SketchLevelDiag {
    public var level = 0, expanded = 0, startStates = 0
    public var maxStage = 0              // furthest anchor index a state had reached (n: all anchors passed)
    public var found = false
    public var timedOut = false          // the attempt ran out of time (or states) before it found a route or proved there was none
    public var heuristic = false         // the search used the A* heuristic
    public var heuristicEdges = 0        // corridor edges the heuristic covers
    public var ms = 0.0
    public var stuckEdgeLen_m = 0.0, stuckEdgeDMax_m = 0.0   // length of that nearest edge and how far from the sketch it strays at most
    public var walkMs = 0.0              // time of the corridor walk alone (0 when it was not run); `ms` includes it
    public var skipped = false           // the corridor network from the start cannot reach every anchor: no staged search was run
    public var reachEdges = 0            // edges the corridor-only search from the start reached (stops counting at `reachCap`)
    public var stuckLat = 0.0, stuckLon = 0.0, stuckRoad_m = 0.0   // the anchor the search never passed: where, and how far from any road
}

public struct SketchSnapResult {
    public var levels: [SketchLevelDiag] = []
    public var points: [[Double]] = []   // [lat, lon], drawing order
    public var edges: [Int] = []
    public var anchors = 0, states = 0
    public var relaxLevel = -1           // attempt that found a route: index into `relax`, or relax.count for the wide-lag attempt; -1: none did
    public var routeLength_m = 0.0
    public var timedOut = false          // no route, and at least one attempt ran out of time (or the whole snap did)
    /// Distance from the sketch (sampled every 100 m) to the nearest road: no route can be closer than this, so a maximum
    /// above the scorer's limit means the sketch cannot pass on this graph whatever the snapper does.
    public var floorMax_m = 0.0, floorP95_m = 0.0, floorMean_m = 0.0
}

extension Engine {
    /// `sketch`: [lat, lon] pairs in drawing order.
    public func snapSketch(_ sketch: [[Double]], params p: SketchSnapParams = SketchSnapParams()) -> SketchSnapResult {
        var out = SketchSnapResult()
        guard sketch.count >= 2 else { return out }
        let line = sketch.map { (lat: $0[0], lon: $0[1]) }
        let matcher = makeMatcher()

        var floor: [Double] = []
        // Nearest road within 3 km. The search widens in steps: the nearest road within a radius is the nearest overall when there is
        // one, and most samples are on a road, so the 3 km query (every edge within 3 km, sorted) is rarely needed.
        for s in Self.resample(line, 100) {
            var d = 3000.0
            for radius in [250.0, 1000, 3000] { if let m = matcher.roads(near: s.lat, s.lon, radius_m: radius).first { d = m.distance_m; break } }
            floor.append(d)
        }
        floor.sort()
        out.floorMax_m = floor.last ?? 0; out.floorP95_m = floor[min(floor.count - 1, Int(Double(floor.count) * 0.95))]
        out.floorMean_m = floor.reduce(0, +) / Double(max(floor.count, 1))

        let anchors = Self.resample(line, p.anchorSpacing_m)
        out.anchors = anchors.count
        // The last attempt repeats the widest setting with a much larger lag: a detour round a barrier (a river with a distant
        // bridge) takes the route far from the next anchor, which the normal lag forbids. Slow (a large search), so it comes last.
        let attempts = p.relax.map { ($0, false) } + (p.relax.count > 1 ? [(p.relax.last!, true)] : [])
        var lastOk = true
        let start = DispatchTime.now().uptimeNanoseconds
        let total = start &+ UInt64(max(p.timeLimit_s, 0) * 1e9)
        for (level, (k, wide)) in attempts.enumerated() {
            let t0 = DispatchTime.now().uptimeNanoseconds
            if t0 >= total { out.timedOut = true; break }
            let r = SketchRouter(graph: graph, matcher: matcher, line: line, anchors: anchors, p: p, relax: k, wideLag: wide)
            r.deadline = min(total, t0 &+ UInt64(max(p.attemptLimit_s, 0) * 1e9))
            r.maxStates = p.attemptMaxStates
            if p.timeLimit_s <= 0 || p.attemptLimit_s <= 0 { r.deadline = 0 }
            // A staged search that cannot succeed is the expensive part, so first check cheaply (a plain walk over the
            // corridor roads, no stages) that the roads connected to the start come within `pass` of every anchor.
            // The first attempt is searched at once (the walk costs time and most sketches succeed there); the wide-lag attempt has
            // the corridor and pass of the one before it, so it reuses that walk's answer.
            let tw = DispatchTime.now().uptimeNanoseconds
            let ok = level == 0 ? true : (wide ? lastOk : r.corridorReaches())
            if r.timedOut { lastOk = false }
            let walkMs = Double(DispatchTime.now().uptimeNanoseconds - tw) / 1e6
            lastOk = ok
            let route = ok && !r.timedOut ? r.solve() : nil
            var dg = SketchLevelDiag(level: level, expanded: r.expanded, startStates: r.startStates, maxStage: r.maxStage,
                                     found: route != nil, ms: Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
            dg.timedOut = r.timedOut; dg.heuristic = r.heur != nil; dg.heuristicEdges = r.heur?.count ?? 0
            dg.skipped = !ok && !r.timedOut; dg.reachEdges = r.reachCount; dg.walkMs = walkMs
            if r.timedOut { out.timedOut = true }
            if route == nil, ok, !r.timedOut, r.maxStage < anchors.count {
                let a = anchors[r.maxStage]
                dg.stuckLat = a.lat; dg.stuckLon = a.lon
                let near = matcher.roads(near: a.lat, a.lon, radius_m: 8000).first
                dg.stuckRoad_m = near?.distance_m ?? 8000
                if let e = near?.edge { let i = r.info(e); dg.stuckEdgeLen_m = i.len; dg.stuckEdgeDMax_m = i.dMax }
            }
            out.levels.append(dg)
            if let route = route {
                out.timedOut = false
                out.points = route.points.map { [$0.lat, $0.lon] }
                out.edges = route.edges; out.states += r.expanded; out.relaxLevel = level
                out.routeLength_m = Self.pathLength(route.points)
                break
            }
            out.states += r.expanded
        }
        return out
    }

    static func pathLength(_ p: [(lat: Double, lon: Double)]) -> Double {
        zip(p, p.dropFirst()).reduce(0) { $0 + dist(($1.0.lat, $1.0.lon), ($1.1.lat, $1.1.lon)) }
    }

    /// Points every `step` metres along the polyline, plus its end.
    static func resample(_ p: [(lat: Double, lon: Double)], _ step: Double) -> [(lat: Double, lon: Double)] {
        guard var prev = p.first else { return [] }
        var out = [prev], carried = 0.0
        for q in p.dropFirst() {
            let d = dist((prev.lat, prev.lon), (q.lat, q.lon))
            var at = step - carried
            while at <= d {
                let t = at / d
                out.append((prev.lat + t * (q.lat - prev.lat), prev.lon + t * (q.lon - prev.lon)))
                at += step
            }
            carried = d - (at - step)
            prev = q
        }
        if let l = p.last, dist((out.last!.lat, out.last!.lon), (l.lat, l.lon)) > 1 { out.append(l) }
        return out
    }
}

private struct MinHeap2 {
    var a: [(c: Double, k: UInt64)] = []
    var isEmpty: Bool { a.isEmpty }
    mutating func push(_ c: Double, _ k: UInt64) {
        a.append((c, k)); var i = a.count - 1
        while i > 0, a[(i - 1) / 2].c > a[i].c { a.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
    }
    mutating func pop() -> (c: Double, k: UInt64) {
        let top = a[0], last = a.removeLast()
        if !a.isEmpty {
            a[0] = last; var i = 0
            while true {
                var m = i; let l = 2 * i + 1, r = l + 1
                if l < a.count, a[l].c < a[m].c { m = l }
                if r < a.count, a[r].c < a[m].c { m = r }
                if m == i { break }
                a.swapAt(i, m); i = m
            }
        }
        return top
    }
}

/// One run of the staged search for one corridor / pass setting.
fileprivate final class SketchRouter {
    let g: Graph, matcher: MapMatcher, anchors: [(lat: Double, lon: Double)]
    let corridor: Double, pass: Double, lag: Double, dev: Double, uTurn: Double
    let cosLat: Double, n: Int
    let ax: [(x: Double, y: Double)]
    var grid: [Int64: [(x: Double, y: Double)]] = [:]
    static let cell = 500.0
    /// Rings of grid cells searched for the nearest sketch point: at most 8 (distances are capped at 4 km, as in PL-2), fewer when
    /// the corridor is narrower: an edge with a point further than the corridor is unusable, so such a distance only has to exceed it.
    lazy var maxRing: Int = min(8, Int((corridor / Self.cell).rounded(.up)) + 1)
    var expanded = 0, startStates = 0, maxStage = 0
    var deadline = UInt64.max, maxStates = Int.max, timedOut = false
    var heur: [Int: Double]?             // A*: lower bound of the cost left after an edge (see buildHeuristic); nil: Dijkstra
    let astar: Bool

    /// Time or state budget spent. Sets `timedOut`.
    func expired() -> Bool {
        if timedOut { return true }
        if expanded >= maxStates || DispatchTime.now().uptimeNanoseconds >= deadline { timedOut = true }
        return timedOut
    }

    struct EdgeInfo { var pts: [(x: Double, y: Double)]; var len: Double; var dMax: Double; var cost: Double }
    var infos: [Int: EdgeInfo] = [:]
    var anchorDist: [UInt64: Double] = [:]

    init(graph: Graph, matcher: MapMatcher, line: [(lat: Double, lon: Double)], anchors: [(lat: Double, lon: Double)], p: SketchSnapParams, relax: Double, wideLag: Bool = false) {
        g = graph; self.matcher = matcher; self.anchors = anchors; astar = p.astar
        corridor = p.corridor_m * relax; pass = p.pass_m * relax; lag = pass + p.lag_m + (wideLag ? 2 * (corridor - p.corridor_m) : 0); dev = p.dev_m; uTurn = p.uTurn_m
        let c = cos(anchors[anchors.count / 2].lat * .pi / 180)
        cosLat = c; n = anchors.count
        ax = anchors.map { let q = xy(($0.lat, $0.lon), c); return (q.x, q.y) }
        for s in Engine.resample(line, 40) {
            let q = xy((s.lat, s.lon), c)
            grid[Self.key(Int(floor(q.x / Self.cell)), Int(floor(q.y / Self.cell))), default: []].append((q.x, q.y))
        }
    }

    static func key(_ cx: Int, _ cy: Int) -> Int64 { Int64(cx) << 32 ^ (Int64(cy) & 0xffff_ffff) }

    /// Distance from (x, y) to the sketch, searching outwards ring by ring; 4 km when nothing is nearer.
    func distToSketch(_ x: Double, _ y: Double) -> Double {
        let cx = Int(floor(x / Self.cell)), cy = Int(floor(y / Self.cell))
        var best = Double.infinity
        for ring in 0...maxRing {
            for dx in -ring...ring { for dy in -ring...ring where max(abs(dx), abs(dy)) == ring {
                for q in grid[Self.key(cx + dx, cy + dy)] ?? [] { best = min(best, hypot(q.x - x, q.y - y)) }
            } }
            if best <= Double(ring) * Self.cell { return best }
        }
        return min(best, min(4000, Double(maxRing + 1) * Self.cell))
    }

    func info(_ e: Int) -> EdgeInfo {  // internal: also used for diagnostics
        if let i = infos[e] { return i }
        let pts = g.shape(e).map { p -> (x: Double, y: Double) in let q = xy((p.lat, p.lon), cosLat); return (q.x, q.y) }
        var len = 0.0, sum = 0.0, cnt = 0.0, dMax = 0.0
        func sample(_ x: Double, _ y: Double) {
            if dMax > corridor { return }  // already unusable: its cost is never used
            let d = distToSketch(x, y); sum += d * d; cnt += 1; dMax = max(dMax, d)
        }
        sample(pts[0].x, pts[0].y)
        for (a, b) in zip(pts, pts.dropFirst()) {
            let l = hypot(b.x - a.x, b.y - a.y), k = max(1, Int((l / 50).rounded(.up)))
            for t in 1...k { let f = Double(t) / Double(k); sample(a.x + f * (b.x - a.x), a.y + f * (b.y - a.y)) }
            len += l
        }
        // The planar shape length stands in for the stored length: frac on an edge is measured along the planar shape.
        let ms = sum / cnt  // mean squared distance: the cost is length * (1 + ms / dev^2)
        let i = EdgeInfo(pts: pts, len: len, dMax: dMax, cost: len * (1 + ms / (dev * dev)))
        infos[e] = i
        return i
    }

    /// Distance from edge e to anchor s.
    func edgeAnchor(_ e: Int, _ s: Int) -> Double {
        let k = UInt64(e) << 24 | UInt64(s)
        if let d = anchorDist[k] { return d }
        let pts = info(e).pts, q = ax[s]
        var best = Double.infinity
        for (a, b) in zip(pts, pts.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(max(((q.x - a.x) * dx + (q.y - a.y) * dy) / l2, 0), 1) : 0
            best = min(best, hypot(q.x - a.x - t * dx, q.y - a.y - t * dy))
        }
        anchorDist[k] = best
        return best
    }

    /// Fraction along edge e of the point on it nearest to q.
    func project(_ e: Int, _ q: (x: Double, y: Double)) -> Double {
        let pts = info(e).pts
        var along = 0.0, best = (d: Double.infinity, at: 0.0)
        for (a, b) in zip(pts, pts.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(max(((q.x - a.x) * dx + (q.y - a.y) * dy) / l2, 0), 1) : 0
            let d = hypot(q.x - a.x - t * dx, q.y - a.y - t * dy)
            if d < best.d { best = (d, along + t * l2.squareRoot()) }
            along += l2.squareRoot()
        }
        return along > 0 ? best.at / along : 0
    }

    static let reachCap = 60_000
    var reachCount = 0

    /// Cheap necessary condition for a route: walking only over corridor edges from the start edges (no stages, no turn
    /// bans), does every anchor have a reached edge within `pass`? A hard corridor can cut the road network into pockets (a
    /// river or a motorway between the sketch and the nearest bridge); then no staged search can succeed, however long it
    /// runs. A walk that reaches `reachCap` edges has left any pocket, so it is taken as connected.
    func corridorReaches() -> Bool {
        var seen = Set<Int>(), stack: [Int] = []
        for m in matcher.roads(near: anchors[0].lat, anchors[0].lon, radius_m: pass) where info(m.edge).dMax <= corridor && seen.insert(m.edge).inserted { stack.append(m.edge) }
        var covered = [Bool](repeating: false, count: n)
        var left = n
        var agrid: [Int64: [Int]] = [:]
        let cell = max(pass, 500)
        for (i, q) in ax.enumerated() { agrid[Self.key(Int(floor(q.x / cell)), Int(floor(q.y / cell))), default: []].append(i) }
        var iter = 0
        while let e = stack.popLast() {
            iter += 1
            if iter & 1023 == 0, expired() { reachCount = seen.count; return false }
            if seen.count >= Self.reachCap { reachCount = seen.count; return true }
            let pts = info(e).pts
            let xs = pts.map { $0.x }, ys = pts.map { $0.y }
            let (x0, x1, y0, y1) = (xs.min()! - pass, xs.max()! + pass, ys.min()! - pass, ys.max()! + pass)
            for cx in Int(floor(x0 / cell))...Int(floor(x1 / cell)) { for cy in Int(floor(y0 / cell))...Int(floor(y1 / cell)) {
                for i in agrid[Self.key(cx, cy)] ?? [] where !covered[i] && edgeAnchor(e, i) <= pass { covered[i] = true; left -= 1 }
            } }
            if left == 0 && seen.count > 0 { /* all anchors covered: keep walking is pointless */ reachCount = seen.count; return true }
            for f in g.outEdges(g.target(e)) where info(f).dMax <= corridor && seen.insert(f).inserted { stack.append(f) }
        }
        reachCount = seen.count
        return left == 0
    }

    static let heurCap = 250_000

    /// A* heuristic: for every corridor edge reachable from the start, the cheapest cost of finishing after it (the cost left once
    /// the edge is driven) in the problem without stages, turn restrictions, U-turn cost and lag: any road path over corridor edges
    /// that ends on an edge within `pass` of the last anchor, paying that edge up to the point nearest the anchor. The real search
    /// only adds constraints, so this never overestimates; it is exact distances in a graph, so it is also consistent.
    /// Returns false (and the search stays Dijkstra) when the reachable corridor is larger than `heurCap` edges or time runs out.
    func buildHeuristic() -> Bool {
        var order: [Int] = [], seen = Set<Int>(), stack: [Int] = []
        // The heuristic gets a third of what is left of the attempt; a corridor too big to cover in that is searched without it.
        let t0 = DispatchTime.now().uptimeNanoseconds
        let hDeadline = deadline == .max ? UInt64.max : t0 &+ (max(deadline, t0) - t0) / 3
        func outOfTime() -> Bool { expired() || DispatchTime.now().uptimeNanoseconds >= hDeadline }
        for m in matcher.roads(near: anchors[0].lat, anchors[0].lon, radius_m: pass) where info(m.edge).dMax <= corridor && seen.insert(m.edge).inserted { stack.append(m.edge) }
        while let e = stack.popLast() {
            order.append(e)
            if order.count > Self.heurCap || (order.count & 1023 == 0 && outOfTime()) { return false }
            for f in g.outEdges(g.target(e)) where info(f).dMax <= corridor && seen.insert(f).inserted { stack.append(f) }
        }
        var preds: [Int: [Int]] = [:]
        for e in order { for f in g.outEdges(g.target(e)) where seen.contains(f) { preds[f, default: []].append(e) } }
        var gv: [Int: Double] = [:], h: [Int: Double] = [:]
        var heap = MinHeap2()
        let last = ax[n - 1]
        for f in order where edgeAnchor(f, n - 1) <= pass {
            let t = info(f).cost * project(f, last)
            gv[f] = t; heap.push(t, UInt64(f))
        }
        var pops = 0
        while !heap.isEmpty {
            let (c, k) = heap.pop(), f = Int(k)
            guard c <= gv[f] ?? .infinity else { continue }
            pops += 1
            if pops & 1023 == 0, outOfTime() { return false }
            for e in preds[f] ?? [] {
                if h[e] == nil { h[e] = c }          // pops come in order, so the first successor to pop is the cheapest
                let nc = info(e).cost + c
                if nc < gv[e] ?? .infinity { gv[e] = nc; heap.push(nc, UInt64(e)) }
            }
        }
        heur = h
        return true
    }

    @inline(__always) func hOf(_ e: Int) -> Double { heur == nil ? 0 : (heur![e] ?? .infinity) }

    func advance(_ e: Int, _ s: Int) -> Int {
        var s = s
        while s < n, edgeAnchor(e, s) <= pass { s += 1 }
        return s
    }

    func solve() -> (points: [(lat: Double, lon: Double)], edges: [Int])? {
        let mask: UInt64 = (1 << 24) - 1
        var dist: [UInt64: Double] = [:], parent: [UInt64: UInt64] = [:]
        var heap = MinHeap2()
        let none = UInt64.max
        var best = (cost: Double.infinity, from: none, edge: -1, fracEnd: 0.0)
        var startFrac: [Int: Double] = [:]
        let last = ax[n - 1]
        if astar, !buildHeuristic() { heur = nil }
        if timedOut { return nil }
        // Start: every usable edge within `pass` of the first anchor, entered at its nearest point.
        for m in matcher.roads(near: anchors[0].lat, anchors[0].lon, radius_m: pass) {
            let i = info(m.edge)
            guard i.dMax <= corridor else { continue }
            let f0 = project(m.edge, ax[0])
            let s1 = advance(m.edge, 0)
            let c0 = (1 - f0) * i.cost + 2 * m.distance_m
            if s1 >= n {
                let fe = project(m.edge, last)
                if fe >= f0, c0 - (1 - fe) * i.cost < best.cost { best = (c0 - (1 - fe) * i.cost, none, m.edge, fe); startFrac[m.edge] = f0 }
                continue
            }
            guard edgeAnchor(m.edge, s1) <= lag else { continue }
            let h0 = hOf(m.edge)
            guard h0 < .infinity else { continue }  // no corridor road path from here reaches the end of the sketch
            let k = UInt64(m.edge) << 24 | UInt64(s1)
            if c0 < dist[k] ?? .infinity { startStates += 1; maxStage = max(maxStage, s1); dist[k] = c0; parent[k] = none; startFrac[m.edge] = f0; heap.push(c0 + h0, k) }
        }
        while !heap.isEmpty {
            let (key, k) = heap.pop()
            if key >= best.cost { break }
            let e = Int(k >> 24), s = Int(k & mask)
            let c = dist[k] ?? .infinity   // cost so far; the heap key above also holds the heuristic
            guard key <= c + hOf(e) + 1e-6 else { continue }
            if expanded & 1023 == 0 || expanded >= maxStates, expired() { return nil }
            expanded += 1
            let twin = g.twin(e)
            for f in g.outEdges(g.target(e)) {
                let fi = info(f)
                guard fi.dMax <= corridor else { continue }
                let banned = g.bansTurn(e, f) { m in
                    var key = k
                    for _ in 1..<m { guard let p = parent[key], p != none else { return nil }; key = p }
                    return parent[key].flatMap { $0 == none ? nil : Int($0 >> 24) }
                }
                if banned { continue }
                let step = c + (f == twin ? uTurn : 0)
                let s1 = advance(f, s)
                if s1 >= n {
                    maxStage = n
                    let fe = project(f, last), total = step + fi.cost * fe
                    if total < best.cost { best = (total, k, f, fe) }
                    continue
                }
                guard edgeAnchor(f, s1) <= lag else { continue }
                let hf = hOf(f)
                guard hf < .infinity else { continue }
                let nk = UInt64(f) << 24 | UInt64(s1), nc = step + fi.cost
                if nc < dist[nk] ?? .infinity { maxStage = max(maxStage, s1); dist[nk] = nc; parent[nk] = k; heap.push(nc + hf, nk) }
            }
        }
        guard best.edge >= 0 else { return nil }
        var chain = [best.edge], key = best.from
        while key != none { chain.append(Int(key >> 24)); key = parent[key] ?? none }
        chain.reverse()
        // Geometry: the first edge from where the route enters it, the last up to the end of the sketch.
        var pts: [(lat: Double, lon: Double)] = []
        func add(_ s: [(lat: Double, lon: Double)]) { for q in s where pts.last.map({ $0.lat != q.lat || $0.lon != q.lon }) ?? true { pts.append(q) } }
        for (idx, e) in chain.enumerated() {
            let f0 = idx == 0 ? (startFrac[e] ?? 0) : 0, f1 = idx == chain.count - 1 ? best.fracEnd : 1
            add(slice(e, f0, f1))
        }
        return (pts, chain)
    }

    /// The part of edge e between fractions f0 and f1 (along the planar shape).
    func slice(_ e: Int, _ f0: Double, _ f1: Double) -> [(lat: Double, lon: Double)] {
        let s = g.shape(e), pts = info(e).pts
        var cum = [0.0]
        for (a, b) in zip(pts, pts.dropFirst()) { cum.append(cum.last! + hypot(b.x - a.x, b.y - a.y)) }
        let total = cum.last!
        guard total > 0, f1 > f0 else { return [s[0]] }
        func at(_ d: Double) -> (lat: Double, lon: Double) {
            for k in 1..<s.count where cum[k] >= d {
                let t = cum[k] > cum[k - 1] ? (d - cum[k - 1]) / (cum[k] - cum[k - 1]) : 0
                return (s[k - 1].lat + t * (s[k].lat - s[k - 1].lat), s[k - 1].lon + t * (s[k].lon - s[k - 1].lon))
            }
            return s.last!
        }
        let (d0, d1) = (f0 * total, f1 * total)
        var out = [at(d0)]
        for k in 1..<s.count where cum[k] > d0 && cum[k] < d1 { out.append(s[k]) }
        out.append(at(d1))
        return out
    }
}
