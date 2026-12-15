// Most-probable-path horizon provider (LB-043, docs/interfaces/horizon.md "Lifecycle").
//
// Per matched fix it sends branch_switch, position, trim, path / extend, update. The tree is grown, never rebuilt,
// while the car stays on it: the main path is extended to `ahead_m`, passed data is trimmed, and a turn onto a
// sub-path makes that sub-path the main path. Offsets are kept in whole decimetres (graph `length_dm`), so they
// never drift. One-ways hold by construction (only edges in the direction of travel exist); turn restrictions,
// including via-way ones, are checked against the path's own edge history.
import Foundation
import LowbridgeEngine

/// One matched GPS fix, as the map matcher (LB-049) gives it.
public struct MatchedFix {
    public var edge: Int?            // nil: no match
    public var edge_offset_m: Double
    public var heading_deg: Double?, speed_mps: Double
    public var time: Date
    public var lat: Double?, lon: Double?  // matched point; taken from the edge shape when nil
    public var accuracy_m: Double?, match_confidence: Double?
    public init(edge: Int?, edge_offset_m: Double, heading_deg: Double? = nil, speed_mps: Double = 0, time: Date,
                lat: Double? = nil, lon: Double? = nil, accuracy_m: Double? = nil, match_confidence: Double? = nil) {
        self.edge = edge; self.edge_offset_m = edge_offset_m; self.heading_deg = heading_deg; self.speed_mps = speed_mps
        self.time = time; self.lat = lat; self.lon = lon; self.accuracy_m = accuracy_m; self.match_confidence = match_confidence
    }
}

/// A route as graph edges; `start_offset_m` is where the route starts on its first edge.
public struct HorizonRoute {
    public var edges: [Int], start_offset_m: Double
    public init(edges: [Int], start_offset_m: Double = 0) { self.edges = edges; self.start_offset_m = start_offset_m }
}

/// Branch probability weights (horizon.md "LB-043 branch probabilities"). A branch's score is the product of its
/// factors; the probabilities at a junction are the scores of the allowed branches, normalised to sum to 1.
public struct BranchWeights {
    /// By graph road_class 0...9 (motorway ... track); `other` for 255.
    public var roadClass = [1.0, 1.0, 0.8, 0.6, 0.5, 0.35, 0.3, 0.1, 0.08, 0.03], other = 0.1
    /// By absolute turn angle: the first band whose limit is >= the angle.
    public var angle: [(maxDeg: Double, w: Double)] = [(20, 1.0), (45, 0.6), (120, 0.35), (160, 0.15), (180, 0.05)]
    /// Same road: same non-empty name, or a shared ref.
    public var sameRoad = 3.0
    /// From a non-ramp road onto a ramp (`_link`).
    public var ontoRamp = 0.5
    /// Route mode: the route branch's probability (or its free probability, if higher).
    public var routeProbability = 0.9
    public init() {}
}

public protocol HorizonProvider {
    mutating func update(fix: MatchedFix) -> [HorizonMessage]
    mutating func resync() -> [HorizonMessage]
}

public final class Horizon: HorizonProvider {
    public let graph: Graph
    public let config: HorizonConfig
    public var weights: BranchWeights
    /// The driver's own junction choices (LB-048). Blended into the branch probabilities of the paths built from now
    /// on; nil or empty: rule weights only, exactly as before. `historyK` is the prior's weight in visits.
    public var history: DrivingHistory?, historyK = PathBlend.k
    /// Vehicle access (Engine.vehicleClosures): closed edges give `allowed: false` branches.
    public var blocked = Set<UInt32>(), inactiveRestrictions = Set<Int>(), hgv = false
    /// The vehicle, for `restriction.blocks_vehicle` and vehicle conditions of speed limits (nil: not known).
    public var vehicle: Vehicle? { didSet { attrs = nil } }
    /// Lateral acceleration behind a `curve` spot's advisory speed: v = sqrt(a x radius).
    public static let curveLateralAccel_mps2 = 2.0
    /// The provider's own copy of what it sent: the same store a consumer runs.
    public private(set) var store = HorizonStore()
    /// Messages the provider's own store rejected (a provider bug; always 0 in the tests and the evaluation).
    public private(set) var storeErrors = 0

    /// Where a path's growth stands: route index of its last edge, its last edges (turn-restriction history), its
    /// end (dm) and every edge it has used (a path never laps a loop).
    struct Cursor {
        var routeIdx: Int?, tail: [Int] = [], dm = 0, seen = Set<Int>()
        var started = false, speed: SpeedSpot?, lanes: Int?, run: CurveRun?  // profile state: last speed spot and lane count, open curve
    }
    struct Aux { var depth: Int, buildP: Double, cur: Cursor }
    var aux: [UInt32: Aux] = [:]
    var route: HorizonRoute?, routeStartDm: [Int] = []  // route distance at the start of each route edge
    var epoch: UInt32 = 0, seq: UInt64 = 0, nextId: UInt32 = 1
    var out: [HorizonMessage] = []
    var carDm = 0, posIdx = 0, lastFix: MatchedFix?
    var attrs: EdgeAttributes?, attrsBucket = 0
    let info: HorizonGraphInfo, country: String, units: String
    static let iso = ISO8601DateFormatter()
    /// A branch switch needs the junction within 250 m of the last position; a match on a sub-path further ahead
    /// is not believed (an `off_horizon` reset instead).
    static let maxSwitchAheadDm = 2500

    public init(graph: Graph, config: HorizonConfig = .init(), weights: BranchWeights = .init(), units: String = "imperial") {
        self.graph = graph; self.config = config; self.weights = weights; self.units = units
        let m = graph.metadata
        info = HorizonGraphInfo(region: m["region"] as? String ?? "", osm_timestamp: m["osm_timestamp"] as? String ?? "",
                                built_at: m["built_at"] as? String ?? "")
        country = m["country"] as? String ?? ""
    }

    // MARK: public API

    public func update(fix: MatchedFix) -> [HorizonMessage] {
        out = []
        lastFix = fix; setTime(fix.time)
        guard let e = fix.edge, e >= 0, e < graph.edgeCount else {
            if store.position != nil || epoch == 0 { reset("no_match") }
            return out
        }
        guard let pos = store.position, let mp = store.paths[pos.path_id] else {
            build(fix, reason: epoch == 0 ? "start" : nil)  // first fix, or matched again after no_match
            return out
        }
        let off = Int((min(max(fix.edge_offset_m, 0), graph.lengthM(e)) * 10).rounded())
        if let k = find(e, in: mp.edges, near: posIdx) {
            let dm = dmOf(mp.edges[k].start_m) + off
            if dm < carDm - dmOf(config.trailing_m) { build(fix, reason: "jump_back"); return out }
            advance(fix, main: mp.id, idx: k, dm: dm, switchedFrom: nil)
        } else if let chain = findBelow(e, mp.id),
                  dmOf(store.paths[chain[0]]!.parent_offset_m!) <= carDm + Self.maxSwitchAheadDm {
            for (from, to) in zip([mp.id] + chain.dropLast(), chain) {
                send(.branchSwitch(HorizonBranchSwitch(from_path_id: from, to_path_id: to,
                                                       junction_offset_m: store.paths[to]!.parent_offset_m!, reason: "turned")))
            }
            let p = chain.last!, base = aux[p]!
            for id in store.descendants(p).union([p]) {  // p is the new root: depths and build probabilities rebase
                aux[id]!.depth -= base.depth
                aux[id]!.buildP /= max(base.buildP, 1e-9)
            }
            let k = find(e, in: store.paths[p]!.edges, near: 0)!
            advance(fix, main: p, idx: k, dm: dmOf(store.paths[p]!.edges[k].start_m) + off, switchedFrom: mp.id)
        } else {
            build(fix, reason: graph.twin(mp.edges[posIdx].edge) == e ? "u_turn" : "off_horizon")
        }
        return out
    }

    public func resync() -> [HorizonMessage] {
        out = []
        if let f = lastFix, f.edge != nil { setTime(f.time); build(f, reason: "start") } else { reset("start") }
        return out
    }

    /// Set, change or clear the route: a `route_changed` reset when the car is already matched.
    public func setRoute(_ r: HorizonRoute?) -> [HorizonMessage] {
        route = r
        if let f = lastFix { setTime(f.time) }
        routeStartDm = r.map { r in
            var acc = -dmOf(r.start_offset_m)
            return r.edges.map { e in defer { acc += lenDm(e) }; return acc }
        } ?? []
        out = []
        if let f = lastFix, f.edge != nil { build(f, reason: "route_changed") }
        return out
    }

    // MARK: lifecycle

    func send(_ b: HorizonMessage.Body) {
        seq += 1
        let m = HorizonMessage(epoch: epoch, seq: seq, body: b)
        do { try store.apply(m) } catch { storeErrors += 1; assertionFailure("horizon store rejected \(m.type): \(error)") }
        out.append(m)
    }

    func reset(_ reason: String) {
        epoch += 1
        send(.reset(HorizonReset(reason: reason)))
        send(.meta(HorizonMeta(graph: info, country: country, driving_side: ["GB", "IE", "IN", "AU", "NZ", "JP", "ZA"].contains(country) ? "left" : "right",
                               units: units, mode: route == nil ? "free" : "route", config: config)))
        aux = [:]
    }

    /// Create (horizon.md Lifecycle 1): the main path starts at the matched edge's source node.
    func build(_ fix: MatchedFix, reason: String?) {
        if let r = reason { reset(r) }
        let e = fix.edge!
        carDm = Int((min(max(fix.edge_offset_m, 0), graph.lengthM(e)) * 10).rounded()); posIdx = 0
        let ri = route?.edges.firstIndex(of: e)
        var cur = Cursor(routeIdx: ri)
        let id = nextId; nextId += 1
        var kids: [HorizonPath] = []
        let gr = grow(id, depth: 0, buildP: 1, prob: 1, &cur, first: e, to: carDm + dmOf(config.ahead_m), kids: &kids)
        let dm = cur.dm
        send(.path(HorizonPath(id: id, parent_id: nil, parent_offset_m: nil, probability: 1, on_route: ri != nil,
                               route_offset_m: ri.map { m(routeStartDm[$0]) }, start_m: 0, end_m: m(dm), end: gr.end,
                               edges: gr.edges, junctions: gr.junctions, profiles: gr.sp.profiles(gr, full: true))))
        aux[id] = Aux(depth: 0, buildP: 1, cur: cur)
        kids.forEach { send(.path($0)) }
        send(.position(position(fix, id, dm: carDm)))
    }

    /// Lifecycle 2-4 for a car on the main path (after any branch switch).
    func advance(_ fix: MatchedFix, main: UInt32, idx: Int, dm: Int, switchedFrom: UInt32?) {
        carDm = dm
        send(.position(position(fix, main, dm: dm)))
        // Trim at edge granularity: the new start is the start of the edge holding the point trailing_m behind.
        var mp = store.paths[main]!
        var cuts: [HorizonTrim.Cut] = [], removed = switchedFrom.map { [$0] } ?? []
        var start = dmOf(mp.start_m)
        if let j = mp.edges.lastIndex(where: { dmOf($0.start_m) <= dm - dmOf(config.trailing_m) }), dmOf(mp.edges[j].start_m) > start {
            start = dmOf(mp.edges[j].start_m)
            cuts.append(.init(path_id: main, start_m: m(start)))
        }
        removed += store.children(main).filter { dmOf(store.paths[$0]!.parent_offset_m!) < start }
        if !cuts.isEmpty || !removed.isEmpty {
            send(.trim(HorizonTrim(cuts: cuts, removed: removed)))
            aux = aux.filter { store.paths[$0.key] != nil }
            mp = store.paths[main]!
        }
        posIdx = mp.edges.lastIndex { dmOf($0.start_m) <= dm } ?? 0
        // Extend the main path back to ahead_m.
        var a = aux[main]!
        if mp.end == "open" && a.cur.dm < dm + dmOf(config.ahead_m) {
            var kids: [HorizonPath] = []
            let gr = grow(main, depth: 0, buildP: a.buildP, prob: 1, &a.cur, first: nil, to: dm + dmOf(config.ahead_m), kids: &kids)
            aux[main] = a
            send(.extend(HorizonExtend(path_id: main, end_m: m(a.cur.dm), end: gr.end, edges: gr.edges, junctions: gr.junctions,
                                       profiles: gr.sp.profiles(gr, full: false))))
            kids.forEach { send(.path($0)) }
        }
        if switchedFrom != nil { refill(main) }
        conditionsChanged(main, fix.time)
    }

    /// After a branch switch the probabilities below the new root rise: build the sub-paths that now qualify, then
    /// send `update` for the junctions whose branches gained a path id.
    func refill(_ main: UInt32) {
        var kids: [HorizonPath] = [], updates: [HorizonUpdate] = [], queue = [main]
        while !queue.isEmpty {
            let x = queue.removeFirst(), p = store.paths[x]!, a = aux[x]!
            queue += store.children(x).filter { x != main || dmOf(store.paths[$0]!.parent_offset_m!) > carDm }
            guard a.depth < config.max_depth else { continue }
            for j in p.junctions where x != main || dmOf(j.offset_m) > carDm {
                var br = j.branches, changed = false
                for i in br.indices where br[i].path_id == nil && br[i].allowed && a.buildP * br[i].probability >= config.min_probability - 1e-9 {
                    let tail = p.edges.filter { $0.start_m < j.offset_m }.suffix(8).map(\.edge)
                    br[i].path_id = sub(x, at: dmOf(j.offset_m), first: br[i].edge, depth: a.depth + 1, buildP: a.buildP * br[i].probability,
                                        prob: p.probability * br[i].probability, tail: tail, kids: &kids)
                    changed = true
                }
                if changed { updates.append(HorizonUpdate(path_id: x, junction_offset_m: j.offset_m, branches: br)) }
            }
        }
        kids.forEach { send(.path($0)) }
        updates.forEach { send(.update($0)) }
    }

    // MARK: growth

    struct Grown { var edges: [HorizonEdge] = [], junctions: [HorizonJunction] = [], sp = Spots(), end = "open", dm = 0, curveTo = 0.0 }

    /// Grow path `id` from its last edge (`tail.last`, or `first`) to the first node at or beyond `target` (dm),
    /// always along the most probable branch (the route branch on the route). Sub-paths for the other branches go
    /// to `kids`, parents first.
    func grow(_ id: UInt32, depth: Int, buildP: Double, prob: Double, _ cur: inout Cursor, first: Int?, to target: Int,
              kids: inout [HorizonPath]) -> Grown {
        var gr = Grown(), last: RoadSpot? = nil
        func add(_ e: Int, step: Bool = true) {
            gr.edges.append(HorizonEdge(edge: e, osm_way_id: graph.wayId(e), start_m: m(cur.dm), length_m: m(lenDm(e))))
            let s = roadSpot(e, at: cur.dm)
            if last.map({ !same($0, s) }) ?? true { gr.sp.road.append(s) }
            last = s
            profiles(e, &cur, &gr.sp)
            cur.dm += lenDm(e); cur.tail.append(e); cur.seen.insert(e)
            if cur.tail.count > 8 { cur.tail.removeFirst() }
            if step && cur.routeIdx != nil { cur.routeIdx! += 1 }
        }
        if let f = first { add(f, step: false) } else if let t = cur.tail.last { last = roadSpot(t, at: 0) }
        while cur.dm < target, let a = cur.tail.last {
            if let ri = cur.routeIdx, ri == route!.edges.count - 1 { gr.end = "destination"; break }
            let v = graph.target(a)
            let tw = graph.twin(a), outs = graph.outEdges(v).filter { $0 != tw }  // never the U-turn onto the same road
            let hist = cur.tail
            let allowed = outs.map { b in
                !blocked.contains(UInt32(b)) && !graph.bansTurn(a, b, hgv: hgv, inactive: inactiveRestrictions) { k in k < hist.count ? hist[hist.count - 1 - k] : nil }
            }
            let ri = cur.routeIdx.flatMap { outs.firstIndex(of: route!.edges[$0 + 1]) }.flatMap { allowed[$0] ? $0 : nil }
            if cur.routeIdx != nil && ri == nil { cur.routeIdx = nil }  // the route cannot go on (should not happen): free from here
            if outs.count == 1 {
                guard allowed[0], ri != nil || !cur.seen.contains(outs[0]) else { gr.end = "dead_end"; break }
                add(outs[0])
                continue
            }
            let lanes = graph.approachLanes(a), rampA = graph.flags(a) & EdgeFlag.link != 0
            let bin = bearing(graph.shape(a), end: true)
            let angles = outs.map { angle(bearing(graph.shape($0), end: false) - bin) }
            let free = probabilities(a, outs, angles, allowed, seen: cur.seen)
            let best = free.indices.filter { free[$0] > 0 }.max { free[$0] < free[$1] || (free[$0] == free[$1] && $0 > $1) }
            guard let best = ri ?? best else { gr.end = "dead_end"; break }
            let c = ri ?? best
            let probs = rounded(ri.map { routed(free, $0, allowed) } ?? free, keep: c)
            var branches: [HorizonBranch] = []
            for (i, b) in outs.enumerated() {
                var pid: UInt32? = i == c ? id : nil
                if i != c && allowed[i] && depth < config.max_depth && buildP * free[i] >= config.min_probability - 1e-9 {
                    pid = sub(id, at: cur.dm, first: b, depth: depth + 1, buildP: buildP * free[i], prob: prob * probs[i], tail: cur.tail, kids: &kids)
                }
                branches.append(HorizonBranch(continuation: i == c, path_id: pid, edge: b, osm_way_id: graph.wayId(b), turn_angle_deg: angles[i],
                                              probability: probs[i], allowed: allowed[i], road_class: graph.roadClassName(b),
                                              road: graph.displayRoad(b),
                                              lane_indices: lanes.flatMap { laneIndices($0, turn: angles[i], ramp: !rampA && graph.flags(b) & EdgeFlag.link != 0) }, on_route: i == ri))
            }
            gr.junctions.append(HorizonJunction(offset_m: m(cur.dm), node: v, osm_node_id: graph.nodeOsmId(v), control: control(a, v),
                                                approach_lanes: lanes.map { HorizonApproachLanes(lanes: $0, starts_at_m: wayStart(cur, id)) },
                                                branches: branches))
            add(outs[c])
        }
        if let ri = cur.routeIdx, ri == route!.edges.count - 1 { gr.end = "destination" }
        if gr.end != "open" { closeCurve(&cur, &gr.sp) }
        gr.dm = cur.dm; gr.curveTo = m(cur.run?.start ?? cur.dm)
        return gr
    }

    /// Build a sub-path of `sub_path_m` from junction `at` (dm on the parent) over edge `first`.
    func sub(_ parent: UInt32, at jdm: Int, first: Int, depth: Int, buildP: Double, prob: Double, tail: [Int], kids: inout [HorizonPath]) -> UInt32 {
        let id = nextId; nextId += 1
        var cur = Cursor(routeIdx: nil, tail: tail), mine: [HorizonPath] = []
        let gr = grow(id, depth: depth, buildP: buildP, prob: prob, &cur, first: first, to: dmOf(config.sub_path_m), kids: &mine)
        let dm = cur.dm
        kids.append(HorizonPath(id: id, parent_id: parent, parent_offset_m: m(jdm), probability: prob, on_route: false, route_offset_m: nil,
                                start_m: 0, end_m: m(dm), end: gr.end, edges: gr.edges, junctions: gr.junctions, profiles: gr.sp.profiles(gr, full: true)))
        kids += mine
        aux[id] = Aux(depth: depth, buildP: buildP, cur: cur)
        return id
    }

    // MARK: branch probabilities

    /// Free-drive probabilities of `outs` from approach edge a: 0 for branches that are not allowed, and for edges
    /// the path has already used (a path does not lap a loop or a roundabout).
    func probabilities(_ a: Int, _ outs: [Int], _ angles: [Double], _ allowed: [Bool], seen: Set<Int>) -> [Double] {
        let la = graph.label(a), refsA = Set(la.ref.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) })
        let rampA = graph.flags(a) & EdgeFlag.link != 0, w = weights
        let s = outs.indices.map { i -> Double in
            let b = outs[i]
            guard allowed[i], !seen.contains(b) else { return 0 }
            let lb = graph.label(b), c = Int(graph.roadClass(b))
            let refsB = Set(lb.ref.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) })
            var x = c < w.roadClass.count ? w.roadClass[c] : w.other
            x *= w.angle.first { abs(angles[i]) <= $0.maxDeg }?.w ?? w.angle.last!.w
            if (!la.name.isEmpty && la.name == lb.name) || !refsA.subtracting([""]).isDisjoint(with: refsB) { x *= w.sameRoad }
            if !rampA && graph.flags(b) & EdgeFlag.link != 0 { x *= w.ontoRamp }
            return x
        }
        let sum = s.reduce(0, +)
        let rule = sum > 0 ? s.map { $0 / sum } : s
        guard sum > 0, let h = history, !h.isEmpty, let n = graph.historyContext(a).flatMap({ h.counts(context: $0) }) else { return rule }
        return PathBlend.blend(rule: rule, counts: outs.map { n[graph.historyChoice($0)] ?? 0 }, k: historyK)
    }

    /// Route mode: the route branch gets max(routeProbability, its free probability); the others share the rest
    /// in proportion to their free probabilities. A route branch with no allowed alternative gets 1.
    func routed(_ free: [Double], _ ri: Int, _ allowed: [Bool]) -> [Double] {
        let others = free.indices.filter { $0 != ri && allowed[$0] }
        guard !others.isEmpty else { return free.indices.map { $0 == ri ? 1 : 0 } }
        let p = max(weights.routeProbability, free[ri]), rest = others.reduce(0) { $0 + free[$1] }
        return free.indices.map { i in i == ri ? p : !allowed[i] ? 0 : rest > 0 ? (1 - p) * free[i] / rest : (1 - p) / Double(others.count) }
    }

    /// Round down to 0.001; the continuation takes what is left, so the branches still sum to 1 and the continuation
    /// stays the largest.
    func rounded(_ p: [Double], keep c: Int) -> [Double] {
        var r = p.map { ($0 * 1000 + 1e-9).rounded(.down) / 1000 }
        r[c] = ((1 - r.indices.filter { $0 != c }.reduce(0) { $0 + r[$1] }) * 1000).rounded() / 1000
        return r
    }

    // MARK: helpers

    func find(_ e: Int, in edges: [HorizonEdge], near k: Int) -> Int? {
        if k < edges.count, let i = edges[k...].firstIndex(where: { $0.edge == e }) { return i }
        return edges[..<min(k, edges.count)].lastIndex { $0.edge == e }
    }

    /// The chain of paths from a child of `main` down to the path holding edge e (breadth first).
    func findBelow(_ e: Int, _ main: UInt32) -> [UInt32]? {
        var queue = store.children(main).map { [$0] }
        while !queue.isEmpty {
            let chain = queue.removeFirst()
            if store.paths[chain.last!]!.edges.contains(where: { $0.edge == e }) { return chain }
            queue += store.children(chain.last!).map { chain + [$0] }
        }
        return nil
    }

    func position(_ f: MatchedFix, _ id: UInt32, dm: Int) -> HorizonPosition {
        let e = f.edge!, off = min(max(f.edge_offset_m, 0), graph.lengthM(e))
        let pt = f.lat.flatMap { la in f.lon.map { (la, $0) } } ?? point(e, off)
        return HorizonPosition(path_id: id, offset_m: m(dm), edge: e, edge_offset_m: (off * 10).rounded() / 10,
                               lat: (pt.0 * 1e6).rounded() / 1e6, lon: (pt.1 * 1e6).rounded() / 1e6, heading_deg: f.heading_deg,
                               speed_mps: (f.speed_mps * 10).rounded() / 10, accuracy_m: f.accuracy_m, match_confidence: f.match_confidence,
                               lane_index: nil, time: Self.iso.string(from: f.time))
    }

    func roadSpot(_ e: Int, at dm: Int) -> RoadSpot {
        let l = graph.label(e), f = graph.flags(e)
        return RoadSpot(at_m: m(dm), road_class: graph.roadClassName(e), name: l.name, ref: l.ref, road: graph.displayRoad(e),
                        link: f & EdgeFlag.link != 0, roundabout: f & EdgeFlag.roundabout != 0, tunnel: f & 32 != 0,
                        bridge: f & 64 != 0, toll: f & EdgeFlag.toll != 0)
    }
    func same(_ a: RoadSpot, _ b: RoadSpot) -> Bool { var x = a; x.at_m = b.at_m; return x == b }

    /// Point at `off` metres along edge e.
    func point(_ e: Int, _ off: Double) -> (Double, Double) {
        let pts = graph.shape(e)
        var seg = [0.0]
        for i in 1..<pts.count { seg.append(seg[i - 1] + metres(pts[i - 1], pts[i])) }
        let d = seg.last! > 0 ? off / graph.lengthM(e) * seg.last! : 0
        let i = max(1, seg.firstIndex { $0 >= d } ?? pts.count - 1), s = seg[i] - seg[i - 1]
        let t = s > 0 ? min(max((d - seg[i - 1]) / s, 0), 1) : 0
        return (pts[i - 1].lat + t * (pts[i].lat - pts[i - 1].lat), pts[i - 1].lon + t * (pts[i].lon - pts[i - 1].lon))
    }

    func lenDm(_ e: Int) -> Int { Int((graph.lengthM(e) * 10).rounded()) }
}

func m(_ dm: Int) -> Double { Double(dm) / 10 }
func dmOf(_ x: Double) -> Int { Int((x * 10).rounded()) }
func angle(_ d: Double) -> Double { d > 180 ? d - 360 : d <= -180 ? d + 360 : d }
func metres(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double {
    let c = cos((a.lat + b.lat) / 2 * .pi / 180), dx = (b.lon - a.lon) * 111_320 * c, dy = (b.lat - a.lat) * 110_574
    return (dx * dx + dy * dy).squareRoot()
}
/// Bearing of a polyline's last (end) or first segment, whole degrees clockwise from north, as the engine rounds it.
func bearing(_ pts: [(lat: Double, lon: Double)], end: Bool) -> Double {
    guard pts.count > 1 else { return 0 }
    let (a, b) = end ? (pts[pts.count - 2], pts[pts.count - 1]) : (pts[0], pts[1])
    let c = cos((a.lat + b.lat) / 2 * .pi / 180)
    let d = atan2((b.lon - a.lon) * 111_320 * c, (b.lat - a.lat) * 110_574) * 180 / .pi
    return (d + 360).truncatingRemainder(dividingBy: 360).rounded()
}
