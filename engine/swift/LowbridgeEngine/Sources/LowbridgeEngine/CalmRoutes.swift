// New-driver routes (ND-5, ND-6; docs/product/new-driver-cues.md, docs/interfaces/calm.md).
//
// ND-5: `hardKinds` marks, for each turn of a route, what is hard about it for someone new to driving in the US:
//   left_across_traffic  a left turn (a right turn in left-hand traffic) of 45 degrees or more at a junction, from a road that also carries
//                        oncoming traffic (a turn out of a one-way road crosses none), not on a roundabout;
//   merge                a ramp that joins a motorway or trunk road;
//   large_intersection   a turn of 45 degrees or more between two primary-or-larger roads (neither a ramp).
// They come from the same bits and angles the search pays turn costs for, so what is marked is what the calm search avoids.
//
// ND-6: with `options.calm` the engine searches again with heavier costs on exactly those things (and on ramps and on motorway and trunk
// kilometres), keeps the result only if it has fewer hard turns and takes no more than `min(20%, 8 minutes)` longer than the fastest, and
// returns both, calm first. The extra costs steer the choice only: every reported time is the ordinary model's. The values are a first guess
// to tune (results/nav/ND-6.md).
import Foundation

/// What makes a turn hard, per `hardKinds`.
public enum HardKind {
    public static let leftAcross = "left_across_traffic", merge = "merge", large = "large_intersection"
}

/// A hard turn on a route: `geometry_index` is the point of the turn in `route.geometry`, `maneuver_index` its maneuver (nil when the turn
/// has none, as a ramp that joins a motorway with no instruction of its own).
public struct HardTurn: Codable, Equatable {
    public var kinds: [String]
    public var geometry_index: Int
    public var location: Coordinate
    public var maneuver_index: Int?
}

/// Hard turns of a route by kind.
public struct HardCounts: Codable, Equatable {
    public var left_across_traffic = 0, merge = 0, large_intersection = 0
    public var total: Int { left_across_traffic + merge + large_intersection }
    public init() {}
    public init(_ turns: [HardTurn]?) {
        for t in turns ?? [] {
            if t.kinds.contains(HardKind.leftAcross) { left_across_traffic += 1 }
            if t.kinds.contains(HardKind.merge) { merge += 1 }
            if t.kinds.contains(HardKind.large) { large_intersection += 1 }
        }
    }
    func minus(_ o: HardCounts) -> HardCounts {
        var r = HardCounts()
        r.left_across_traffic = left_across_traffic - o.left_across_traffic; r.merge = merge - o.merge; r.large_intersection = large_intersection - o.large_intersection
        return r
    }
}

/// What the calm choice costs and saves against the fastest route (on `routes[0]` of a calm request).
public struct CalmTradeoff: Codable, Equatable {
    /// `calm`: `routes[0]` is the calmer route and `routes[1]` the fastest. `fastest`: only the fastest came back, and `reason` says why.
    public var chosen: String
    /// For `chosen == "fastest"`: `already_calm` (it has no hard turn), `no_calmer_route` (nothing has fewer), `over_cap` (every calmer route takes more than the cap longer), `too_long` (the trip is over `max_fastest_s`) or `low_memory` (a long trip on a phone with too little memory free): no calm search was made in the last two.
    public var reason: String?
    /// Seconds the chosen route takes over the fastest (0 when it is the fastest) and the most a calm route may take over it.
    public var extra_s: Double, cap_s: Double
    public var fastest_duration_s: Double
    /// Hard turns on the fastest route, on the chosen one, and how many fewer the chosen one has (never negative when `chosen == "calm"`).
    public var fastest: HardCounts, route: HardCounts, fewer: HardCounts
    /// The strength of the calm costs that gave this route (1 = full, then halved until the route fits the cap); nil for `fastest`.
    public var strength: Double?
    /// One plain sentence for the route card, e.g. "2 min longer, 3 fewer left turns across traffic". Measured differences only.
    public var summary: String
}

/// Values of the calm profile (ND-6). Seconds are added to the cost the search minimises, never to a reported time.
public struct CalmParams: Codable, Equatable {
    /// Added to a left turn across oncoming traffic (the sigmoid of `oncoming_penalty_s` tapers it by angle: about 24 s at 90 degrees).
    public var left_across_s = 25.0
    /// A ramp joining a motorway or trunk road; a turn between two primary-or-larger roads.
    public var merge_s = 60.0, large_intersection_s = 20.0
    /// Per km of ramp, and per km of motorway or trunk road.
    public var ramp_s_per_km = 30.0, big_road_s_per_km = 3.0
    /// A calm route may take at most min(`max_extra_fraction` x the fastest time, `max_extra_s`) longer (a first guess, to be tuned).
    public var max_extra_fraction = 0.2, max_extra_s = 480.0
    /// No calm search for a trip whose fastest route takes longer than this (72 hours, so every drive in the contiguous US gets one). It was 2 hours,
    /// from a measurement on a whole-country join with no long-trip thinning (results/nav/ND-6.md). With the app's settings, where long trips are
    /// planned on thinned roads mapped from files, the calm search adds little memory (results/nav/ND-6b.md).
    public var max_fastest_s = 259_200.0
    /// Strengths tried in order, strongest first; the first route that fits the cap and has fewer hard turns wins.
    public var strengths: [Double] = [1, 0.5, 0.25]
    public init() {}
}

struct CalmTurnCosts {
    let mergeMs: Int64, largeMs: Int64
    /// "Avoid hard lefts" (HardLefts.swift): the cost of a hard left and of a U-turn, and which turns are hard.
    var leftMs: Int64 = 0, lefts: LeftTurnModel? = nil
    /// Also "Avoid hard lefts": extra for turning into a service road, so a route does not cut through parking lots to save a left.
    var serviceMs: Int64 = 0
    /// "Prefer my usual roads" (UsualWays.swift): the cost of leaving a known junction another way, and the usual ways.
    var usualMs: Int64 = 0, usual: UsualTurns? = nil
}

extension IntersectionModel {
    /// What is hard about the turn from edge `a` into edge `k`, in the order left_across_traffic, merge, large_intersection.
    func hardKinds(_ a: Int, _ k: Int) -> [String] {
        let ra = rec[a], rk = rec[k]
        let d = Int(Int8(bitPattern: UInt8(truncatingIfNeeded: rk) &- UInt8(truncatingIfNeeded: ra >> 8)))  // bearing change, 256 steps a turn, clockwise positive
        let junction = ra & (1 << 17) != 0, roundabout = (ra | rk) & (1 << 16) != 0
        var out: [String] = []
        if junction && !roundabout && (rightHand ? d <= -32 : d >= 32) && g.twin(a) != nil { out.append(HardKind.leftAcross) }
        if ra & (1 << 20) != 0 && rk & (1 << 21) != 0 { out.append(HardKind.merge) }
        if junction && !roundabout && ra & rk & (1 << 22) != 0 && abs(d) >= 32 { out.append(HardKind.large) }
        return out
    }

    /// This model with the calm costs of `c` at `strength` (cached): the angle tables with a heavier oncoming-traffic term, and extra costs on merges and large intersections.
    func calmVariant(_ c: CalmParams, strength: Double) -> IntersectionModel {
        if let v = calmVariants[strength] { return v }
        var p = params
        p.oncoming_penalty_s += c.left_across_s * strength
        let v = IntersectionModel(calmOf: self, params: p, calm: CalmTurnCosts(mergeMs: Int64((c.merge_s * strength * 1000).rounded()), largeMs: Int64((c.large_intersection_s * strength * 1000).rounded())))
        calmVariants[strength] = v
        return v
    }

    /// `base` plus the calm edge costs: ramps and motorway or trunk kilometres. Route choice only. The last two are kept.
    func calmCosts(_ base: EdgeCosts, _ c: CalmParams, strength: Double) -> EdgeCosts {
        let key = "\(base.id)/\(strength)"
        if let i = calmCostCache.firstIndex(where: { $0.key == key }) {
            let hit = calmCostCache.remove(at: i); calmCostCache.append(hit)
            return hit.costs
        }
        var wt = base.wt
        for e in 0..<wt.count {
            let r = rec[e]
            let perKm = r & (1 << 20) != 0 ? c.ramp_s_per_km : r & (1 << 21) != 0 ? c.big_road_s_per_km : 0
            if perKm > 0 { wt[e] = UInt32(min(Double(wt[e]) + g.lengthM(e) * perKm * strength, Double(UInt32.max / 4)).rounded()) }  // m x s/km = ms
        }
        let costs = EdgeCosts(wt: wt, revW: g.revEdge.map { wt[Int($0)] }, band: base.band, tripConstantS: base.tripConstantS, endDelayMs: base.endDelayMs)
        if calmCostCache.count >= 2 { calmCostCache.removeFirst() }
        calmCostCache.append((key, costs))
        return costs
    }
}

extension Engine {
    /// Hard turns of a route made of `edges` (piece `i` of the route is `edges[i]`), with the geometry index each starts at.
    func hardTurns(_ t: IntersectionModel, edges: [Int], startIdx: [Int], coords: [LL], _ mans: inout [Maneuver]) -> [HardTurn] {
        var out: [HardTurn] = []
        guard edges.count > 1 else { return out }
        for i in 1..<edges.count {
            let kinds = t.hardKinds(edges[i - 1], edges[i])
            guard !kinds.isEmpty, i < startIdx.count else { continue }
            let gi = startIdx[i], p = coords[min(gi, coords.count - 1)]
            let mi = mans.indices.first { mans[$0].geometry_index == gi && mans[$0].type != "depart" && mans[$0].type != "arrive" }
            if let mi { mans[mi].hard = kinds }
            out.append(HardTurn(kinds: kinds, geometry_index: gi, location: Coordinate(lat: (p.lat * 1e6).rounded() / 1e6, lon: (p.lon * 1e6).rounded() / 1e6), maneuver_index: mi))
        }
        return out
    }

    func wantsCalm(_ req: RouteRequest) -> Bool {
        req.options?.calm == true && (req.waypoints ?? []).isEmpty && req.vehicle?.hgv != true && req.options?.intersection_costs != false
    }

    /// Marks an answer to a calm request whose easier route was not looked for: the fastest route stands, and `reason` says why.
    func calmSkipped(_ resp: inout RouteResponse, reason: String) {
        guard var f = resp.route else { return }
        let counts = HardCounts(f.hard_turns), cap = min(calmParams.max_extra_fraction * f.duration_s, calmParams.max_extra_s)
        f.tradeoff = CalmTradeoff(chosen: "fastest", reason: reason, extra_s: 0, cap_s: cap, fastest_duration_s: f.duration_s, fastest: counts, route: counts,
                                  fewer: HardCounts(), strength: nil, summary: "A calmer route was not looked for: the phone is short of memory.")
        resp.route = f; resp.routes = [f]
    }

    /// The fastest route and, if there is one inside the cap with fewer hard turns, a calmer one (ND-6). Runs under the request lock.
    func computeCalm(_ req: RouteRequest, _ ctx: RequestContext) throws -> Computed {
        var r = req
        r.options?.alternatives = nil; r.options?.calm = nil
        // A calm variant holds its base model, and with it the whole graph: kept after the request, every graph searched calmly stays in memory.
        defer { intersectionModel?.calmVariants = [:]; intersectionModel?.calmCostCache = [] }
        let fast = try compute(r, ctx).route, cp = calmParams
        let fastCounts = HardCounts(fast.hard_turns), cap = min(cp.max_extra_fraction * fast.duration_s, cp.max_extra_s)
        func fastest(_ reason: String) -> Computed {
            var f = fast
            let text = reason == "already_calm" ? "The fastest route has no hard turns." : reason == "too_long" ? "A calmer route is not looked for on a trip this long."
                : "No calmer route within \(Self.minutes(cap))."
            f.tradeoff = CalmTradeoff(chosen: "fastest", reason: reason, extra_s: 0, cap_s: cap, fastest_duration_s: fast.duration_s, fastest: fastCounts, route: fastCounts,
                                      fewer: HardCounts(), strength: nil, summary: text)
            return Computed(route: f, routes: [f])
        }
        guard fast.duration_s <= cp.max_fastest_s else { return fastest("too_long") }
        guard fastCounts.total > 0 else { return fastest("already_calm") }
        var sawCloser = false, overCap = false
        for s in cp.strengths {
            if ctx.cancelled { throw RouteError.cancelled }
            ctx.calmScale = s
            defer { ctx.calmScale = nil }
            let c = try compute(r, ctx).route
            if c.edge_ids == fast.edge_ids { break }  // heavier costs changed nothing, lighter ones will not either
            let counts = HardCounts(c.hard_turns)
            guard counts.total < fastCounts.total else { sawCloser = true; continue }
            let extra = c.duration_s - fast.duration_s
            guard extra <= cap else { overCap = true; continue }
            var calm = c, f = fast
            f.tradeoff = nil
            let fewer = fastCounts.minus(counts)
            calm.tradeoff = CalmTradeoff(chosen: "calm", reason: nil, extra_s: max(extra, 0), cap_s: cap, fastest_duration_s: fast.duration_s, fastest: fastCounts, route: counts,
                                         fewer: fewer, strength: s, summary: Self.summary(extra: extra, fewer: fewer))
            return Computed(route: calm, routes: [calm, f])
        }
        _ = sawCloser
        return fastest(overCap ? "over_cap" : "no_calmer_route")
    }

    static func minutes(_ s: Double) -> String { "\(max(Int((s / 60).rounded()), 1)) min" }

    /// "2 min longer, 3 fewer left turns across traffic" (the biggest saving first, at most two).
    static func summary(extra: Double, fewer: HardCounts) -> String {
        let t = extra < 30 ? "About the same time" : "\(minutes(extra)) longer"
        func n(_ k: Int, _ one: String, _ many: String) -> String? { k > 0 ? "\(k) fewer \(k == 1 ? one : many)" : nil }
        let parts = [(fewer.left_across_traffic, n(fewer.left_across_traffic, "left turn across traffic", "left turns across traffic")),
                     (fewer.merge, n(fewer.merge, "highway merge", "highway merges")),
                     (fewer.large_intersection, n(fewer.large_intersection, "large intersection", "large intersections"))]
            .filter { $0.1 != nil }.sorted { $0.0 > $1.0 }.prefix(2).compactMap { $0.1 }
        return ([t] + parts).joined(separator: ", ")
    }
}
