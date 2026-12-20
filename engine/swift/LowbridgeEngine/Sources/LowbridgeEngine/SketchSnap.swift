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
import Foundation

public struct SketchSnapParams {
    public var anchorSpacing_m = 500.0
    public var corridor_m = 1400.0       // an edge is usable only if all of it is within this of the sketch
    public var pass_m = 900.0            // the route must come within this of every anchor, in order
    public var lag_m = 2500.0            // the next anchor to pass is never further than pass_m + this from the route
    public var dev_m = 400.0             // cost weight: an edge d metres off costs length * (1 + (d / dev_m)^2)
    public var uTurn_m = 400.0           // extra cost of reversing onto the twin edge, in weighted metres
    public var relax: [Double] = [1, 1.15, 1.3, 1.5, 1.75, 2, 2.5, 3.5]  // corridor and pass multipliers tried in turn; then the widest again with a wide lag
    public init() {}
}

/// What one search at one relax level did (for diagnosing a failed or slow snap).
public struct SketchLevelDiag {
    public var level = 0, expanded = 0, startStates = 0
    public var maxStage = 0              // furthest anchor index a state had reached (n: all anchors passed)
    public var found = false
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
        for s in Self.resample(line, 100) { floor.append(matcher.roads(near: s.lat, s.lon, radius_m: 3000).first?.distance_m ?? 3000) }
        floor.sort()
        out.floorMax_m = floor.last ?? 0; out.floorP95_m = floor[min(floor.count - 1, Int(Double(floor.count) * 0.95))]
        out.floorMean_m = floor.reduce(0, +) / Double(max(floor.count, 1))

        let anchors = Self.resample(line, p.anchorSpacing_m)
        out.anchors = anchors.count
        // The last attempt repeats the widest setting with a much larger lag: a detour round a barrier (a river with a distant
        // bridge) takes the route far from the next anchor, which the normal lag forbids. Slow (a large search), so it comes last.
        let attempts = p.relax.map { ($0, false) } + (p.relax.count > 1 ? [(p.relax.last!, true)] : [])
        var lastOk = true
        for (level, (k, wide)) in attempts.enumerated() {
            let r = SketchRouter(graph: graph, matcher: matcher, line: line, anchors: anchors, p: p, relax: k, wideLag: wide)
            let t0 = DispatchTime.now().uptimeNanoseconds
            // A staged search that cannot succeed is the expensive part, so first check cheaply (a plain walk over the
            // corridor roads, no stages) that the roads connected to the start come within `pass` of every anchor.
            // The first attempt is searched at once (the walk costs time and most sketches succeed there); the wide-lag attempt has
            // the corridor and pass of the one before it, so it reuses that walk's answer.
            let tw = DispatchTime.now().uptimeNanoseconds
            let ok = level == 0 ? true : (wide ? lastOk : r.corridorReaches())
            let walkMs = Double(DispatchTime.now().uptimeNanoseconds - tw) / 1e6
            lastOk = ok
            let route = ok ? r.solve() : nil
            var dg = SketchLevelDiag(level: level, expanded: r.expanded, startStates: r.startStates, maxStage: r.maxStage,
                                     found: route != nil, ms: Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
            dg.skipped = !ok; dg.reachEdges = r.reachCount; dg.walkMs = walkMs
            if route == nil, ok, r.maxStage < anchors.count {
                let a = anchors[r.maxStage]
                dg.stuckLat = a.lat; dg.stuckLon = a.lon
                let near = matcher.roads(near: a.lat, a.lon, radius_m: 8000).first
                dg.stuckRoad_m = near?.distance_m ?? 8000
                if let e = near?.edge { let i = r.info(e); dg.stuckEdgeLen_m = i.len; dg.stuckEdgeDMax_m = i.dMax }
            }
            out.levels.append(dg)
            if let route = route {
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
    var expanded = 0, startStates = 0, maxStage = 0

    struct EdgeInfo { var pts: [(x: Double, y: Double)]; var len: Double; var dMax: Double; var cost: Double }
    var infos: [Int: EdgeInfo] = [:]
    var anchorDist: [UInt64: Double] = [:]

    init(graph: Graph, matcher: MapMatcher, line: [(lat: Double, lon: Double)], anchors: [(lat: Double, lon: Double)], p: SketchSnapParams, relax: Double, wideLag: Bool = false) {
        g = graph; self.matcher = matcher; self.anchors = anchors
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
        for ring in 0...8 {
            for dx in -ring...ring { for dy in -ring...ring where max(abs(dx), abs(dy)) == ring {
                for q in grid[Self.key(cx + dx, cy + dy)] ?? [] { best = min(best, hypot(q.x - x, q.y - y)) }
            } }
            if best <= Double(ring) * Self.cell { return best }
        }
        return min(best, 4000)
    }

    func info(_ e: Int) -> EdgeInfo {  // internal: also used for diagnostics
        if let i = infos[e] { return i }
        let pts = g.shape(e).map { p -> (x: Double, y: Double) in let q = xy((p.lat, p.lon), cosLat); return (q.x, q.y) }
        var len = 0.0, sum = 0.0, cnt = 0.0, dMax = 0.0
        func sample(_ x: Double, _ y: Double) { let d = distToSketch(x, y); sum += d * d; cnt += 1; dMax = max(dMax, d) }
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
        while let e = stack.popLast() {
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
            let k = UInt64(m.edge) << 24 | UInt64(s1)
            if c0 < dist[k] ?? .infinity { startStates += 1; maxStage = max(maxStage, s1); dist[k] = c0; parent[k] = none; startFrac[m.edge] = f0; heap.push(c0, k) }
        }
        while !heap.isEmpty {
            let (c, k) = heap.pop()
            if c >= best.cost { break }
            guard c <= dist[k] ?? .infinity else { continue }
            expanded += 1
            let e = Int(k >> 24), s = Int(k & mask)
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
                let nk = UInt64(f) << 24 | UInt64(s1), nc = step + fi.cost
                if nc < dist[nk] ?? .infinity { maxStage = max(maxStage, s1); dist[nk] = nc; parent[nk] = k; heap.push(nc, nk) }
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
