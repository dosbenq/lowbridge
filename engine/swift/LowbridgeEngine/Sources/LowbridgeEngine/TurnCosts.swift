// Turn and intersection costs (LB-197, route.md `options.intersection_costs`, docs/interfaces/costs.md).
//
// Two parts, so the search change stays small:
//   - per edge, folded into an `EdgeCosts` array (the existing cost hook): delays at traffic signals, stop signs and give-way
//     signs on the edge's approach (direction-aware, graph.md `FEATURES`), and an urban slowdown of the lower road classes;
//   - per turn, charged by the edge-based search (SearchTurns.swift): a cost by turn angle and side of the road (a left turn
//     across oncoming traffic costs more than a right turn in a right-hand-traffic country, the mirror image elsewhere) and a
//     U-turn cost.
// Every constant is in `IntersectionParams`; the defaults are the values tuned in LB-197 (results/rq/LB-197.md).
import Foundation

/// Constants of the turn and intersection model. Missing keys in a JSON override keep their defaults.
public struct IntersectionParams: Codable, Equatable {
    // Defaults: LB-197, tuned on the even-id half of the 500 LB-192 trips against Valhalla (results/rq/LB-197.md); OSRM's
    // car.lua values (7.5 s, 1.075, 2 s, 20 s, 2 s signal, 2 s stop, 1 s give-way) were the starting point.
    /// Turn duration by angle: OSRM's sigmoid (car.lua `process_turn`), maxing out at `turn_penalty_s` for the sharpest turn.
    /// `turn_bias` > 1 makes turns away from oncoming traffic cheaper (right turns in right-hand traffic).
    public var turn_penalty_s = 10.0, turn_bias = 1.075
    /// Extra for a turn across oncoming traffic at a junction (not on a roundabout), tapered by the same sigmoid shape.
    public var oncoming_penalty_s = 4.0
    /// Added to the angle cost of a U-turn (driving back along the road piece just driven).
    public var u_turn_s = 40.0
    /// Entering a service road (parking aisle, driveway, alley) from another class: a slow turn in, and it keeps routes from
    /// cutting through parking lots (Valhalla's `service_penalty`).
    public var service_penalty_s = 15.0
    /// Delays at junction controls on the approach the route drives.
    public var traffic_signals_s = 12.0, stop_s = 3.0, all_way_stop_s = 4.0, give_way_s = 1.0
    /// A road counts as urban when its 0.01 degree grid cell has at least this many junctions per km2.
    public var urban_junctions_per_km2 = 15.0
    /// Midday travel time over speed-limit time by graph road class name, for urban edges and for all others (missing classes: 1). Ramps (link roads)
    /// use the class `link`. An urban edge is never faster than the same class outside towns.
    /// Computed from public speed measurements by ml/typical/typical_speeds.py (NAV-3); `TypicalSpeedTests` compares them with its output.
    public var urban_time_factor: [String: Double] = ["motorway": 1.02, "trunk": 1.0, "primary": 1.21, "secondary": 1.38, "tertiary": 1.38, "unclassified": 1.38, "residential": 1.25, "living_street": 1.25, "service": 1.25]
    public var rural_time_factor: [String: Double] = ["motorway": 0.97, "trunk": 0.96, "primary": 0.9, "secondary": 1.03, "tertiary": 1.03, "unclassified": 1.03]
    /// Travel time by hour relative to midday on urban edges, `weekday` and `weekend` (TypicalSpeeds.swift); empty: the same all day.
    public var day_profile: [String: DayProfile] = DayProfile.us
    /// Route choice only, never part of a reported time: seconds a route must save for each extra km of minor road (unclassified, residential, living
    /// street, service, track) it uses. Heavy trucks choose their route by `TruckChoice` instead. Without it a few saved signals buy long back-road shortcuts (results/nav/NAV-3.md).
    public var minor_road_s_per_km = 15.0
    /// "right" or "left"; nil: from the graph's `METADATA.country`.
    public var driving_side: String? = nil

    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        var p = IntersectionParams()
        func v(_ k: CodingKeys, _ x: inout Double) throws { if let y = try c.decodeIfPresent(Double.self, forKey: k) { x = y } }
        try v(.turn_penalty_s, &p.turn_penalty_s); try v(.turn_bias, &p.turn_bias); try v(.oncoming_penalty_s, &p.oncoming_penalty_s)
        try v(.u_turn_s, &p.u_turn_s); try v(.service_penalty_s, &p.service_penalty_s); try v(.traffic_signals_s, &p.traffic_signals_s); try v(.stop_s, &p.stop_s)
        try v(.all_way_stop_s, &p.all_way_stop_s); try v(.give_way_s, &p.give_way_s); try v(.urban_junctions_per_km2, &p.urban_junctions_per_km2)
        if let f = try c.decodeIfPresent([String: Double].self, forKey: .urban_time_factor) { p.urban_time_factor = f }
        if let f = try c.decodeIfPresent([String: Double].self, forKey: .rural_time_factor) { p.rural_time_factor = f }
        if let f = try c.decodeIfPresent([String: DayProfile].self, forKey: .day_profile) { p.day_profile = f }
        try v(.minor_road_s_per_km, &p.minor_road_s_per_km)
        p.driving_side = try c.decodeIfPresent(String.self, forKey: .driving_side)
        self = p
    }

    /// Read a JSON override (any subset of the keys).
    public static func load(path: String) throws -> IntersectionParams {
        guard let data = FileManager.default.contents(atPath: path) else { throw SpeedsError(message: "\(path): not readable") }
        return try JSONDecoder().decode(IntersectionParams.self, from: data)
    }
}

/// ISO 3166 countries that drive on the left (the graph's `METADATA.country`); everything else drives on the right.
let leftHandCountries: Set<String> = ["GB", "IE", "IN", "AU", "NZ", "JP", "ZA", "MY", "SG", "TH", "ID", "HK", "PK", "BD", "LK", "KE",
                                      "UG", "TZ", "ZM", "ZW", "MW", "MZ", "BW", "NA", "JM", "TT", "BB", "BS", "CY", "MT", "MU", "NP", "BT",
                                      "BN", "MO", "FJ", "PG", "GY", "SR", "IM", "JE", "GG"]

/// The turn and intersection model precomputed for one graph and one parameter set.
public final class IntersectionModel {
    let g: Graph
    public let params: IntersectionParams
    public let rightHand: Bool
    /// One packed record per edge for the search's hot loop: bits 0-7 bearing at the start (leaving the source, 256 steps per
    /// turn), 8-15 bearing at the end (arriving at the target), 16 roundabout, 17 the target is a junction (3 or more distinct
    /// neighbour nodes; a node with 2 is a bend, where going on is free and turning round is not allowed), 18 the target is a
    /// dead end (1 neighbour: turning round is the only way on), 19 the edge is a service road, 20 a ramp (link road), 21 a motorway or trunk
    /// that is not a ramp, 22 a primary road or larger that is not a ramp (ND-5: `hardKinds`, ND-6: the calm profile).
    let rec: UnsafeMutablePointer<UInt32>
    /// false in a calm variant (`calmVariant`), which borrows the base model's `rec`.
    let ownsRec: Bool
    /// Extra turn costs of the calm profile (ND-6); nil in the ordinary model.
    let calm: CalmTurnCosts?
    /// Turn cost in ms by bearing change (out - in, wrapping), 256 entries each: `tbl` at a junction, `tblRb` where either edge
    /// is on a roundabout (no oncoming traffic to cross).
    let tbl: UnsafeMutablePointer<Int32>, tblRb: UnsafeMutablePointer<Int32>, uturnMs: Int64, serviceMs: Int64
    let junctions: Int
    /// Per-edge delays in ms (sparse): traffic signals, and stop or give-way signs.
    let signalMs: [Int: UInt32], stopMs: [Int: UInt32]
    /// Per edge: row of `factors` (road class, `link` = 10, other = 11), plus 16 for an urban edge.
    let kind: [UInt8]
    public let urbanEdges: Int
    /// Junctions per 0.01 degree grid cell.
    let junctionCells: [Int64: Int]
    /// The last few base tables, newest last (one per time of day).
    var baseCache: [(at: TimeOfDay, costs: EdgeCosts)] = []
    var learnedCache: [Int: EdgeCosts] = [:]
    /// The last two search tables with the minor-road preference, by the table they were made from.
    var preferenceCache: [(key: Int, costs: EdgeCosts)] = []
    var truckCache: EdgeCosts?
    /// Calm variants by scale, and their edge weights (CalmRoutes.swift); they live and die with this model.
    var calmVariants: [Double: IntersectionModel] = [:]
    var calmCostCache: [(key: String, costs: EdgeCosts)] = []
    /// Which turns are hard lefts (HardLefts.swift); built on first use, only when a request asks to avoid them.
    lazy var leftTurns = LeftTurnModel(g, rec: rec, rightHand: rightHand)
    /// The model a calm variant borrows `rec` from, kept so the bytes outlive it.
    private let owner: IntersectionModel?
    /// Fixed linear projection of the graph's nodes to metres, for the search potentials (SearchTurns.swift).
    let proj: Projection
    var vmaxCache: [Int: Double] = [:], vmaxGraph: Double? = nil

    /// A calm variant of `b` (CalmRoutes.swift): the same graph data, its own angle tables from `p`, and the extra turn costs `c`.
    init(calmOf b: IntersectionModel, params p: IntersectionParams, calm c: CalmTurnCosts) {
        g = b.g; params = p; rightHand = b.rightHand; rec = b.rec; ownsRec = false; calm = c; owner = b
        let (a, r) = Self.angleTables(p, rightHand: b.rightHand)
        let tp = UnsafeMutablePointer<Int32>.allocate(capacity: 256), rp = UnsafeMutablePointer<Int32>.allocate(capacity: 256)
        for d in 0..<256 { tp[d] = a[d]; rp[d] = r[d] }
        tbl = tp; tblRb = rp; uturnMs = b.uturnMs; serviceMs = b.serviceMs; junctions = b.junctions
        signalMs = b.signalMs; stopMs = b.stopMs; kind = b.kind; urbanEdges = b.urbanEdges; junctionCells = b.junctionCells; proj = b.proj
    }

    /// `towns`: squares known to be towns, for a graph that does not have all their side streets.
    public init(_ g: Graph, _ p: IntersectionParams = .init(), towns: TownSquares? = nil) {
        self.g = g; params = p
        let country = (g.metadata["country"] as? String ?? "US").uppercased()
        rightHand = p.driving_side.map { $0 != "left" } ?? !leftHandCountries.contains(country)
        let n = g.nodeCount, m = g.edgeCount
        // Bearings from the end node to the first shape point at least 10 m away (else the other end).
        var ob = [UInt8](repeating: 0, count: m), ib = ob, rb = [Bool](repeating: false, count: m)
        let recP = UnsafeMutablePointer<UInt32>.allocate(capacity: max(m, 1)), t = UnsafeMutablePointer<Int32>.allocate(capacity: 256)
        let tr = UnsafeMutablePointer<Int32>.allocate(capacity: 256)
        rec = recP; tbl = t; tblRb = tr; ownsRec = true; calm = nil; owner = nil
        var pts: [LL] = []
        func byte(_ a: LL, _ b: LL) -> UInt8 { UInt8(Int((bearing(a, b) / 360 * 256).rounded()) & 255) }
        for e in 0..<m {
            pts.removeAll(keepingCapacity: true)
            let o = g.rec(4, e, 32, 0)
            g.walk(e) { pts.append(($0, $1)) }
            let last = pts.count - 1
            var i = 1
            while i < last && dist(pts[0], pts[i]) < 10 { i += 1 }
            ob[e] = byte(pts[0], pts[i])
            var j = last - 1
            while j > 0 && dist(pts[j], pts[last]) < 10 { j -= 1 }
            ib[e] = byte(pts[j], pts[last])
            rb[e] = g.ld(o + 26, UInt16.self) & EdgeFlag.roundabout != 0
        }
        var rd = [UInt8](repeating: 0, count: n), nb: [UInt32] = []
        for v in 0..<n {
            nb.removeAll(keepingCapacity: true)
            for k in g.outEdges(v) where !nb.contains(g.tgt[k]) { nb.append(g.tgt[k]) }
            for j in Int(g.revFirst[v])..<Int(g.revFirst[v + 1]) where !nb.contains(g.revSrc[j]) { nb.append(g.revSrc[j]) }
            rd[v] = UInt8(min(nb.count, 255))
        }
        junctions = rd.reduce(0) { $0 + ($1 >= 3 ? 1 : 0) }
        for e in 0..<m {
            recP[e] = UInt32(ob[e]) | UInt32(ib[e]) << 8 | (rb[e] ? 1 << 16 : 0) | (rd[Int(g.tgt[e])] >= 3 ? 1 << 17 : 0) | (rd[Int(g.tgt[e])] == 1 ? 1 << 18 : 0)
                | (g.roadClass(e) == 8 ? 1 << 19 : 0)
            let link = g.flags(e) & EdgeFlag.link != 0, rc = g.roadClass(e)
            if link { recP[e] |= 1 << 20 } else if rc <= 1 { recP[e] |= 1 << 21 }
            if !link && rc <= 2 { recP[e] |= 1 << 22 }
        }
        let (angle, roundabout) = Self.angleTables(p, rightHand: rightHand)
        for d in 0..<256 { t[d] = angle[d]; tr[d] = roundabout[d] }
        uturnMs = Int64((p.u_turn_s * 1000).rounded()); serviceMs = Int64((p.service_penalty_s * 1000).rounded())
        // Junction controls, one linear pass over FEATURES (or NODE_FLAGS on graphs before 1.2).
        var sig: [Int: UInt32] = [:], stop: [Int: UInt32] = [:]
        let sigOne = UInt32((p.traffic_signals_s * 1000).rounded()), stopOne = UInt32((p.stop_s * 1000).rounded())
        let allMs = UInt32((p.all_way_stop_s * 1000).rounded()), gwMs = UInt32((p.give_way_s * 1000).rounded())
        func isSignal(_ u: Int) -> Bool { g.nodeFlags(u) & 1 != 0 }
        /// A signal at the end of a short edge that starts at a signal is the second half of one junction (a dual carriageway
        /// crossing mapped as two or four signal nodes): one stop, not two.
        func sameJunction(_ e: Int, _ frac: Double) -> Bool { frac > 0.999 && g.lengthM(e) < 30 && isSignal(g.source(e)) }
        if let s = g.sec[20] {
            for r in 0..<(s.len / 12) {
                let o = s.off + 12 * r
                let e = Int(g.ld(o, UInt32.self)), frac = Double(g.ld(o + 8, UInt16.self)) / 65535
                let type = g.ld(o + 10, UInt8.self), dir = g.ld(o + 11, UInt8.self)
                switch type {
                case 3:
                    if !sameJunction(e, frac) { sig[e] = sigOne }
                case 1, 2:
                    let all = type == 1 && g.string(g.ld(o + 4, UInt32.self)) == "all"
                    guard dir != 0 || g.minorApproach(e, frac) else { continue }
                    stop[e] = max(stop[e] ?? 0, type == 2 ? gwMs : all ? allMs : stopOne)
                default: continue
                }
            }
        } else {
            for e in 0..<m {
                let f = g.nodeFlags(g.target(e))
                if f & 1 != 0 && !sameJunction(e, 1) { sig[e] = sigOne }
                if f & 6 != 0 && g.minorApproach(e, 1) { stop[e] = f & 2 != 0 ? stopOne : gwMs }
            }
        }
        signalMs = sig.filter { $0.value > 0 }; stopMs = stop.filter { $0.value > 0 }
        // Town or country: junction density on a 0.01 degree grid.
        let known = towns.flatMap { $0.density >= p.urban_junctions_per_km2 ? $0 : nil }
        var cells: [Int64: Int] = [:], kd = [UInt8](repeating: 11, count: m), nu = 0
        func cell(_ u: Int) -> Int64 { Self.densityCell(g.coord(node: u)) }
        for v in 0..<n where rd[v] >= 3 { cells[cell(v), default: 0] += 1 }
        junctionCells = cells
        var town = [Int8](repeating: -1, count: n)  // by node, so that its edges do not each look the square up
        for e in 0..<m {
            let f = g.flags(e), rc = g.roadClass(e), u = Int(g.src[e])
            if f & EdgeFlag.ferry != 0 { continue }
            kd[e] = f & EdgeFlag.link != 0 ? 10 : min(rc, 11)
            if town[u] < 0 {
                let km2 = 1.1132 * cos(g.coord(node: u).lat * .pi / 180) * 1.1057
                let sq = cell(u)
                town[u] = Double(cells[sq] ?? 0) / km2 >= p.urban_junctions_per_km2 || known?.squares.contains(sq) == true ? 1 : 0
            }
            if town[u] == 1 { kd[e] |= 16; nu += 1 }
        }
        kind = kd; urbanEdges = nu
        var la0 = 90.0, la1 = -90.0
        for v in 0..<n { let c = g.coord(node: v); la0 = min(la0, c.lat); la1 = max(la1, c.lat) }
        proj = Projection(g, midLat: n > 0 ? (la0 + la1) / 2 : 0)
    }

    /// Angle tables (OSRM car.lua process_turn, with its constants as the starting point): turn cost in ms by bearing change, at a
    /// junction and on a roundabout (no oncoming traffic to cross).
    static func angleTables(_ p: IntersectionParams, rightHand: Bool) -> (junction: [Int32], roundabout: [Int32]) {
        let bias = rightHand ? p.turn_bias : 1 / p.turn_bias
        var t = [Int32](repeating: 0, count: 256), tr = t
        for d in 0..<256 {
            let ang = Double(Int8(bitPattern: UInt8(d))) * 360 / 256  // positive: clockwise, a right turn
            let s = ang >= 0 ? p.turn_penalty_s / (1 + exp(-((13 / bias) * ang / 180 - 6.5 * bias)))
                             : p.turn_penalty_s / (1 + exp(-((13 * bias) * -ang / 180 - 6.5 / bias)))
            let crosses = rightHand ? ang < 0 : ang > 0
            let onc = crosses ? p.oncoming_penalty_s / (1 + exp(-(13 * abs(ang) / 180 - 3.25))) : 0
            tr[d] = Int32((s * 1000).rounded()); t[d] = Int32(((s + onc) * 1000).rounded())
        }
        return (t, tr)
    }

    static func densityCell(_ c: LL) -> Int64 { Int64((c.lat / 0.01).rounded(.down)) << 32 | Int64(Int32((c.lon / 0.01).rounded(.down))) & 0xFFFF_FFFF }
    /// Junctions per km2 in the 0.01 degree grid cell of the edge's start.
    func density(_ e: Int) -> Double {
        let c = g.coord(node: Int(g.src[e]))
        return Double(junctionCells[Self.densityCell(c)] ?? 0) / (1.1132 * cos(c.lat * .pi / 180) * 1.1057)
    }

    /// Fastest straight-line speed (projected metres per ms) over every edge under `costs` (nil: graph weights): the bound that
    /// keeps the search potentials consistent. Weights the search adds on top (avoid and alternative penalties) only raise costs.
    func vmax(_ costs: EdgeCosts?) -> Double {
        if let c = costs, let v = vmaxCache[c.id] { return v }
        if costs == nil, let v = vmaxGraph { return v }
        let w = costs?.wt ?? g.wt
        var best = 1e-6
        for e in 0..<g.edgeCount {
            let (x0, y0) = proj.xy(Int(g.src[e])), (x1, y1) = proj.xy(Int(g.tgt[e]))
            best = max(best, ((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)).squareRoot() / Double(max(w[e], 1)))
        }
        best *= 1.000001  // rounding margin
        if let c = costs { vmaxCache[c.id] = best } else { vmaxGraph = best }
        return best
    }

    deinit { if ownsRec { rec.deallocate() }; tbl.deallocate(); tblRb.deallocate() }

    /// The turn cost function over raw buffers (the search passes its own views of the graph's source and target arrays).
    func fn(src: UnsafePointer<UInt32>, tgt: UnsafePointer<UInt32>) -> TurnFn {
        TurnFn(rec: rec, tbl: tbl, tblRb: tblRb, uturn: uturnMs, service: serviceMs + (calm?.serviceMs ?? 0), src: src, tgt: tgt, edges: g.edgeBase,
               mergeMs: calm?.mergeMs ?? 0, largeMs: calm?.largeMs ?? 0,
               leftMs: calm?.leftMs ?? 0, open: calm?.lefts?.open, lefts: calm?.lefts,
               usualMs: calm?.usualMs ?? 0, usualAt: calm?.usual?.at, usual: calm?.usual)
    }

    /// Cost in ms of driving edge a then edge k (k leaves a's target); `TurnFn.forbidden` for a U-turn at a bend.
    func turnMs(_ a: Int, _ k: Int) -> Int64 {
        g.src.withUnsafeBufferPointer { s in g.tgt.withUnsafeBufferPointer { t in fn(src: s.baseAddress!, tgt: t.baseAddress!)(a, k) } }
    }

    /// Turn costs along a path: element i is the cost of the turn into edge i (0 for the first).
    func pathTurns(_ p: [Int]) -> [Int64] {
        g.src.withUnsafeBufferPointer { s in g.tgt.withUnsafeBufferPointer { t in
            let f = fn(src: s.baseAddress!, tgt: t.baseAddress!)
            return p.indices.map { $0 == 0 ? 0 : max(0, f(p[$0 - 1], p[$0])) }
        } }
    }

    /// Midday-relative factors on the speed-limit time by `kind` at a time of day.
    func factors(_ t: TimeOfDay) -> [Double] { Self.factors(params, t) }
    static let classNames = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "living_street", "service", "track", "link", "other"]
    static func factors(_ p: IntersectionParams, _ t: TimeOfDay) -> [Double] {
        (0..<32).map { k in
            let c = k & 15
            guard c < 12 else { return 1 }
            let rural = p.rural_time_factor[classNames[c]] ?? 1
            guard k & 16 != 0 else { return rural }
            return max((p.urban_time_factor[classNames[c]] ?? 1) * (c <= 1 ? t.freewayFactor : t.streetFactor), rural)
        }
    }
    /// The emptiest hour of the profile: free flow.
    static func freeFlow(_ p: IntersectionParams) -> TimeOfDay {
        func low(_ v: KeyPath<DayProfile, [Double]>) -> Int { Int(((p.day_profile.values.flatMap { $0[keyPath: v] }.min() ?? 1) - 1) / TimeOfDay.step) }
        return TimeOfDay(street: low(\.street), freeway: low(\.freeway))
    }

    /// Edge weights of the base model: speed-limit time x the typical-speed factor of its class, place and time of day + signal, stop and
    /// give-way delays. The last few times of day are cached.
    func baseCosts(_ t: TimeOfDay = .midday) -> EdgeCosts {
        if let i = baseCache.firstIndex(where: { $0.at == t }) {
            let hit = baseCache.remove(at: i); baseCache.append(hit)
            return hit.costs
        }
        let m = g.edgeCount, f = factors(t)
        var wt = [UInt32](repeating: 0, count: m)
        func weight(_ x: Double) -> UInt32 { UInt32(max(1, min(x.rounded(), Double(UInt32.max / 4)))) }
        for e in 0..<m { wt[e] = weight(Double(g.wt[e]) * f[Int(kind[e])]) }
        // Signals and signs are on few edges: two dictionary lookups on every edge cost more than the rest of this table.
        for delayed in [signalMs.keys, stopMs.keys] {
            for e in delayed { wt[e] = weight(Double(g.wt[e]) * f[Int(kind[e])] + Double(signalMs[e] ?? 0) + Double(stopMs[e] ?? 0)) }
        }
        let free = factors(Self.freeFlow(params)), kind = kind, g = g
        let c = EdgeCosts(wt: wt, revW: g.revEdge.map { wt[Int($0)] }, band: "base", tripConstantS: 0,
                          endDelayMs: signalMs.merging(stopMs) { $0 + $1 }, freeMs: { Double(g.wt[$0]) * free[Int(kind[$0])] })
        if baseCache.count >= 2 { baseCache.removeFirst() }
        baseCache.append((t, c))
        return c
    }

    /// The times a heavy truck's route is chosen by: LB-197's, the same all day. NAV-3's speeds, signal delay and minor-road preference moved truck routes without
    /// making them better (results/nav/NAV-3.md), so trucks take only their arrival times from the new costs.
    enum TruckChoice {
        static let urbanJunctionsPerKm2 = 25.0, signalMs: UInt32 = 2000
        /// By graph road class code, ramps included: tertiary and unclassified 1.15; residential, living street and service 1.25.
        static func urbanFactor(_ roadClass: UInt8) -> Double { switch roadClass { case 4, 5: return 1.15; case 6, 7, 8: return 1.25; default: return 1 } }
    }
    func truckChoice() -> EdgeCosts {
        if let c = truckCache { return c }
        let m = g.edgeCount
        var wt = [UInt32](repeating: 0, count: m)
        func weight(_ e: Int, _ delay: Double) -> UInt32 {
            let f = TruckChoice.urbanFactor(g.roadClass(e))
            let x = Double(g.wt[e]) * (f != 1 && density(e) >= TruckChoice.urbanJunctionsPerKm2 ? Double(Float(f)) : 1) + delay
            return UInt32(max(1, min(x.rounded(), Double(UInt32.max / 4))))
        }
        for e in 0..<m { wt[e] = weight(e, 0) }
        func delayed(_ e: Int) { wt[e] = weight(e, Double(signalMs[e] == nil ? 0 : TruckChoice.signalMs) + Double(stopMs[e] ?? 0)) }
        for e in signalMs.keys { delayed(e) }
        for e in stopMs.keys { delayed(e) }
        let c = EdgeCosts(wt: wt, revW: g.revEdge.map { wt[Int($0)] }, band: "base", tripConstantS: 0,
                          endDelayMs: signalMs.mapValues { _ in TruckChoice.signalMs }.merging(stopMs) { $0 + $1 })
        truckCache = c
        return c
    }

    /// What the search minimises: `base` plus the minor-road preference; nil when there is none. Times are still read from the costs behind `base`.
    func preferenceCosts(_ base: EdgeCosts) -> EdgeCosts? {
        let perKm = params.minor_road_s_per_km, key = base.id
        guard perKm > 0 else { return nil }
        if let i = preferenceCache.firstIndex(where: { $0.key == key }) {
            let hit = preferenceCache.remove(at: i); preferenceCache.append(hit)
            return hit.costs
        }
        var wt = base.wt
        for e in 0..<wt.count where (5...9).contains(kind[e] & 15) {
            wt[e] = UInt32(min(Double(wt[e]) + g.lengthM(e) * perKm, Double(UInt32.max / 4)).rounded())  // m x s/km = ms
        }
        let c = EdgeCosts(wt: wt, revW: g.revEdge.map { wt[Int($0)] }, band: base.band, tripConstantS: base.tripConstantS, endDelayMs: base.endDelayMs)
        if preferenceCache.count >= 2 { preferenceCache.removeFirst() }
        preferenceCache.append((key, c))
        return c
    }

    /// Learned weights (speeds.md: factor x speed-limit time + the learned signal penalty) plus the stop and give-way delays,
    /// which the learned model has no term for. Signals and the urban slowdown are not added: the learned factors and signal
    /// penalty were fitted to replace them. Cached per learned table.
    func learnedCosts(_ l: EdgeCosts) -> EdgeCosts {
        if let c = learnedCache[l.id] { return c }
        var wt = l.wt
        for (e, ms) in stopMs { wt[e] = UInt32(min(UInt64(wt[e]) + UInt64(ms), UInt64(UInt32.max / 4))) }
        let c = EdgeCosts(wt: wt, revW: g.revEdge.map { wt[Int($0)] }, band: l.band, tripConstantS: l.tripConstantS, endDelayMs: stopMs)
        learnedCache[l.id] = c
        return c
    }

    /// Counts for reports and tests.
    public var stats: (signals: Int, stops: Int, urbanEdges: Int, junctions: Int) { (signalMs.count, stopMs.count, urbanEdges, junctions) }

    /// The base model's edge weights, and the potential bound in km/h, for reports.
    public var baseCostsPublic: EdgeCosts { baseCosts() }
    public func vmaxKmh(_ c: EdgeCosts?) -> Double { vmax(c) * 3600 }

    /// What the model sees along a route, one row per edge, for calibration (NAV-3, `lowbridge-cells calibrate`): road class, link flag,
    /// speed-tag flag, speed_kmh, junctions per km2, share of the edge driven (per mille), length (dm), weight_ms, signal ms, sign ms, turn ms
    /// (the turn into the edge), bearing change of that turn (degrees, clockwise positive), and the node it is at (0 bend, 1 junction, 2 roundabout).
    public func trace(_ r: Route) -> [[Int]] {
        let ids = r.edge_ids ?? [], turns = pathTurns(ids)
        var along = 0.0, out: [[Int]] = []
        for (i, e) in ids.enumerated() {
            let len = g.lengthM(e), a = i == 0 && len > 0 ? min(max((r.start_offset_m ?? 0) / len, 0), 1) : 0
            var part = len * (1 - a)
            if i == ids.count - 1 { part = min(max(r.distance_m - along, 0), part) }
            along += part
            let f = g.flags(e), prev = i > 0 ? rec[ids[i - 1]] : 0
            let d = i > 0 ? Int(Int8(bitPattern: UInt8(truncatingIfNeeded: rec[e]) &- UInt8(truncatingIfNeeded: prev >> 8))) * 360 / 256 : 0
            let node = i > 0 && (prev | rec[e]) & (1 << 16) != 0 ? 2 : prev & (1 << 17) != 0 ? 1 : 0
            let share = len > 0 ? Int((part / len * 1000).rounded()) : 1000, speed = Int(g.ld(g.rec(4, e, 32, 29), UInt8.self))
            var row = [Int(g.roadClass(e)), f & EdgeFlag.link != 0 ? 1 : 0, f & 128 != 0 ? 1 : 0, speed, Int(density(e).rounded()), share]
            row += [Int((len * 10).rounded()), Int(g.wt[e]), Int(signalMs[e] ?? 0), Int(stopMs[e] ?? 0), Int(turns[i]), d, node]
            out.append(row)
        }
        return out
    }

    /// Public view of the turn cost, for tests and reports.
    public func turnCost(from a: Int, to k: Int) -> Double { Double(turnMs(a, k)) / 1000 }
}

/// Equirectangular projection at one fixed latitude: a true Euclidean metric, so straight-line potentials are consistent.
struct Projection {
    let base: UnsafeRawPointer, kx: Double, ky: Double
    init(_ g: Graph, midLat: Double) {
        base = g.nodeBase; ky = 110_574 * 1e-7; kx = 111_320 * cos(midLat * .pi / 180) * 1e-7
    }
    @inline(__always) func xy(_ v: Int) -> (Double, Double) {
        (Double(base.loadUnaligned(fromByteOffset: 8 * v + 4, as: Int32.self)) * kx, Double(base.loadUnaligned(fromByteOffset: 8 * v, as: Int32.self)) * ky)
    }
}

/// Turn cost in ms of edge a then edge k, over raw buffers (see `IntersectionModel.rec`). U-turns are allowed at junctions and
/// dead ends, at `u_turn_s` plus the angle cost; turning round in the middle of a road (a bend node) is `forbidden` (-1): the
/// origin and destination already seed both directions of their road, so no route needs it, and it is what the LB-193 u_turn
/// detector flags.
struct TurnFn {
    static let forbidden: Int64 = -1
    let rec: UnsafeMutablePointer<UInt32>, tbl: UnsafeMutablePointer<Int32>, tblRb: UnsafeMutablePointer<Int32>, uturn: Int64, service: Int64
    let src: UnsafePointer<UInt32>, tgt: UnsafePointer<UInt32>, edges: UnsafeRawPointer
    /// Calm profile only (ND-6): a ramp joining a motorway or trunk, and a turn between two primary or larger roads. 0 otherwise.
    var mergeMs: Int64 = 0, largeMs: Int64 = 0
    /// "Avoid hard lefts" only: what a hard left and a U-turn cost on top. 0 and nil otherwise.
    var leftMs: Int64 = 0, open: UnsafeMutablePointer<Bool>? = nil, lefts: LeftTurnModel? = nil
    /// "Prefer my usual roads" only: what leaving a known junction another way than usual costs. 0 and nil otherwise.
    var usualMs: Int64 = 0, usualAt: UnsafeMutablePointer<Bool>? = nil, usual: UsualTurns? = nil
    @inline(__always) func callAsFunction(_ a: Int, _ k: Int) -> Int64 {
        let ra = rec[a], rk = rec[k]
        let d = Int(UInt8(truncatingIfNeeded: rk) &- UInt8(truncatingIfNeeded: ra >> 8))
        // Back along the same road piece: the reverse edge has the same length (EDGES.length_dm).
        if tgt[k] == src[a] && edges.loadUnaligned(fromByteOffset: 32 * k + 8, as: UInt32.self) == edges.loadUnaligned(fromByteOffset: 32 * a + 8, as: UInt32.self) {
            return ra & (3 << 17) == 0 ? TurnFn.forbidden : uturn + Int64(tbl[d]) + leftMs
        }
        var svc = rk & ~ra & (1 << 19) != 0 ? service : 0  // onto a service road from another class
        if mergeMs != 0 && ra & (1 << 20) != 0 && rk & (1 << 21) != 0 { svc += mergeMs }  // ramp onto a motorway or trunk
        if let usualAt, usualAt[Int(tgt[a])], let usual, usual.leaves(a, k) { svc += usualMs }
        if ra & (1 << 17) == 0 { return svc }
        if largeMs != 0 && ra & rk & (1 << 22) != 0 && abs(Int(Int8(truncatingIfNeeded: d))) >= 32 { svc += largeMs }  // a turn of 45 degrees or more between big roads
        if let open, open[Int(tgt[a])], let lefts, lefts.isHard(a, k) { svc += leftMs }
        return svc + Int64((ra | rk) & (1 << 16) != 0 ? tblRb[d] : tbl[d])
    }
}
