// "Avoid hard lefts" (`options.no_hard_lefts`, every driver level; docs/interfaces/hard-lefts.md).
//
// A hard left is a left turn (a right turn in left-hand traffic) or a U-turn, onto or across a big road, at a junction where the map shows no
// traffic light and no all-way stop. With the option on, the engine routes as usual, and when that route has such turns it searches again with a
// heavy cost on them, keeping the result only if it has fewer and is not much longer. Turns that stay are listed on the route.
//
// The map does not show every light, so nothing here says a route has no such turn, only what the map shows.
import Foundation

/// A hard left that is on a route. `geometry_index` is the point of the turn in `route.geometry`, `road` the road turned into ("" if unnamed).
public struct UnlitLeft: Codable, Equatable {
    public var geometry_index: Int
    public var location: Coordinate
    public var maneuver_index: Int?
    public var road: String
    /// The road turned from.
    public var from_road: String
    public var u_turn: Bool
}

/// What the option did (on the first route of a request with `options.no_hard_lefts`).
public struct LeftsTradeoff: Codable, Equatable {
    /// `changed`: the first route avoids hard lefts that the route without the option has, and `routes[1]` is the fastest. `unchanged`: `reason` says why.
    public var chosen: String
    /// For `unchanged`: `none_on_route`, `no_better_route`, `over_cap`, `too_long` or `low_memory`.
    public var reason: String?
    /// Seconds the first route takes over the fastest, the seconds the option added to the route there would be without it, and the most it may add.
    public var extra_s: Double, added_s: Double, cap_s: Double
    /// Hard lefts on the route there would be without the option, and on the first route.
    public var before: Int, after: Int
}

public struct HardLeftParams: Codable, Equatable {
    /// Seconds added to the search's cost of each hard left (and of each U-turn) at full strength, more than the most the option may add; never
    /// part of a reported time.
    public var penalty_s = 900.0
    /// Strengths tried in order; the first route inside the cap with fewer hard lefts wins.
    public var strengths: [Double] = [1, 0.35, 0.12]
    /// The option adds at most this share of the fastest time, but never less than `min_cap_s` nor more than `max_cap_s` (a first guess, to be tuned).
    public var max_added_fraction = 0.25, min_cap_s = 180.0, max_cap_s = 600.0
    /// No second search for a trip whose route takes longer than this.
    public var max_fastest_s = 259_200.0
    public init() {}
    public func cap(fastest: Double) -> Double { min(max(max_added_fraction * fastest, min_cap_s), max_cap_s) }
}

/// Which turns of a graph are hard lefts. Built once per graph, on first use.
final class LeftTurnModel {
    /// The biggest road class that counts as big: trunk (1), primary and secondary (3). Nobody turns across a motorway at grade.
    static let bigClasses: ClosedRange<UInt8> = 1...3
    /// A light or all-way stop this close along a road belongs to the junction (stop lines, divided roads).
    static let reachM = 40.0
    let g: Graph
    let rec: UnsafeMutablePointer<UInt32>, rightHand: Bool
    /// By node: a big road meets it, and the map shows no light and no all-way stop there.
    let open: UnsafeMutablePointer<Bool>

    init(_ g: Graph, rec: UnsafeMutablePointer<UInt32>, rightHand: Bool) {
        self.g = g; self.rec = rec; self.rightHand = rightHand
        let n = g.nodeCount, m = g.edgeCount
        let p = UnsafeMutablePointer<Bool>.allocate(capacity: max(n, 1))
        p.initialize(repeating: false, count: max(n, 1))
        open = p
        for e in 0..<m where Self.big(g, e) { p[g.source(e)] = true; p[g.target(e)] = true }
        var controlled = [Bool](repeating: false, count: n)
        var stopSign = [Bool](repeating: false, count: m)  // a stop sign at the edge's end
        for u in 0..<n where g.nodeFlags(u) & (1 | 8) != 0 { controlled[u] = true }  // signals, mini roundabout
        if let s = g.sec[20] {
            for r in 0..<(s.len / 12) {
                let o = s.off + 12 * r
                let e = Int(g.ld(o, UInt32.self)), frac = Double(g.ld(o + 8, UInt16.self)) / 65535
                let type = g.ld(o + 10, UInt8.self), len = g.lengthM(e)
                let atEnd = (1 - frac) * len <= Self.reachM, atStart = frac * len <= Self.reachM
                if type == 3 || (type == 1 && g.string(g.ld(o + 4, UInt32.self)) == "all") {
                    if atEnd { controlled[g.target(e)] = true }
                    if atStart { controlled[g.source(e)] = true }
                } else if type == 1 && atEnd && (g.ld(o + 11, UInt8.self) != 0 || g.minorApproach(e, frac)) { stopSign[e] = true }  // a sign at the junction itself is the lesser road's
            }
        }
        // A stop sign on every road that comes in is an all-way stop, tagged so or not.
        for u in 0..<n where p[u] && !controlled[u] {
            var ways = 0, stops = 0
            for j in Int(g.revFirst[u])..<Int(g.revFirst[u + 1]) {
                let e = Int(g.revEdge[j])
                if g.roadClass(e) >= 8 { continue }  // driveways and tracks
                ways += 1
                if stopSign[e] || g.nodeFlags(u) & 2 != 0 && g.sec[20] == nil { stops += 1 }
            }
            if ways >= 3 && stops == ways { controlled[u] = true }
        }
        // The other half of a divided road's junction is a few metres on.
        var spread = controlled
        for e in 0..<m where g.lengthM(e) <= Self.reachM {
            let a = g.source(e), b = g.target(e)
            if controlled[a] { spread[b] = true }
            if controlled[b] { spread[a] = true }
        }
        for u in 0..<n where spread[u] { p[u] = false }
    }

    deinit { open.deallocate() }

    static func big(_ g: Graph, _ e: Int) -> Bool { bigClasses.contains(g.roadClass(e)) && g.flags(e) & (EdgeFlag.link | EdgeFlag.ferry) == 0 }

    /// Bearing change from edge a into edge k, 256 steps a turn, clockwise positive.
    private func turn(_ a: Int, _ k: Int) -> Int { Int(Int8(bitPattern: UInt8(truncatingIfNeeded: rec[k]) &- UInt8(truncatingIfNeeded: rec[a] >> 8))) }

    /// Whether going back the way the car came, from edge a onto edge k.
    private func reverses(_ a: Int, _ k: Int) -> Bool { g.target(k) == g.source(a) && g.lengthM(k) == g.lengthM(a) }

    /// Whether the turn from edge a into edge k (k leaves a's target) is a hard left.
    func isHard(_ a: Int, _ k: Int) -> Bool {
        let v = g.target(a)
        guard open[v], rec[a] & (1 << 17) != 0, (rec[a] | rec[k]) & (1 << 16) == 0 else { return false }  // a junction, no roundabout
        if reverses(a, k) { return true }
        let d = turn(a, k)
        guard rightHand ? d <= -32 : d >= 32 else { return false }  // 45 degrees or more towards the oncoming side
        if goesOn(a, k, d) { return false }
        if g.twin(a) != nil { return true }  // leaving a two-way road: its oncoming lane is crossed
        if Self.big(g, k) && g.twin(k) != nil { return true }  // into a two-way big road: its near lanes are crossed
        return crossesOtherSide(a, k)
    }

    /// The same road bending: same name or number and class, and no other road of any size goes on straighter.
    private func goesOn(_ a: Int, _ k: Int, _ d: Int) -> Bool {
        guard g.roadClass(a) == g.roadClass(k) else { return false }
        let x = g.label(a), y = g.label(k)
        guard (!x.name.isEmpty && x.name == y.name) || (!x.ref.isEmpty && x.ref == y.ref) else { return false }
        return !g.outEdges(g.target(a)).contains { o in
            o != k && !reverses(a, o) && g.roadClass(o) <= 4 && g.flags(o) & EdgeFlag.link == 0 && abs(turn(a, o)) < abs(d)
        }
    }

    /// From one side of a divided road, a short way over to where the other side comes the opposite way.
    private func crossesOtherSide(_ a: Int, _ k: Int) -> Bool {
        guard g.lengthM(k) <= Self.reachM else { return false }
        let w = g.target(k), road = g.label(a)
        let want = UInt8(truncatingIfNeeded: rec[a] >> 8) &+ 128
        func opposite(_ e: Int, _ bearing: UInt32) -> Bool {
            guard e != k, Self.big(g, e), abs(Int(Int8(bitPattern: UInt8(truncatingIfNeeded: bearing) &- want))) <= 32, g.twin(e) == nil else { return false }
            let l = g.label(e)
            return (road.name.isEmpty && road.ref.isEmpty) || l.name == road.name && l.ref == road.ref
        }
        if g.outEdges(w).contains(where: { opposite($0, rec[$0]) }) { return true }
        return (Int(g.revFirst[w])..<Int(g.revFirst[w + 1])).contains { let e = Int(g.revEdge[$0]); return opposite(e, rec[e] >> 8) }
    }
}

extension IntersectionModel {
    /// What turning into a service road costs on top while avoiding hard lefts (a destination there is still reached).
    static let cutThroughMs: Int64 = 120_000

    /// This model with a heavy cost on hard lefts and on turning round (which a route could otherwise trade a left for). `lefts` is the unchanged model's.
    func avoidingLefts(_ lefts: LeftTurnModel, ms: Int64) -> IntersectionModel {
        IntersectionModel(calmOf: self, params: params, calm: CalmTurnCosts(mergeMs: calm?.mergeMs ?? 0, largeMs: calm?.largeMs ?? 0, leftMs: ms, lefts: lefts,
                                                                     serviceMs: Self.cutThroughMs))
    }
}

extension Engine {
    func wantsNoHardLefts(_ req: RouteRequest) -> Bool {
        req.options?.no_hard_lefts == true && req.vehicle?.hgv != true && req.options?.intersection_costs != false
    }

    /// The hard lefts of a finished route, found from the edges it drives. A turn is left out where the route does not pass the junction
    /// (it starts, ends or stops short of it), and two halves of one crossing count once.
    func unlitLefts(_ route: Route) -> [UnlitLeft] {
        let ids = route.edge_ids ?? [], line = route.geometry.coordinates
        guard ids.count > 1 else { return [] }
        let model = intersections.leftTurns
        var out: [UnlitLeft] = [], at = 0, along = 0.0, measured = 0, last = -1000.0
        for i in 1..<ids.count {
            let a = ids[i - 1], k = ids[i]
            let v = graph.target(a)
            guard graph.source(k) == v, model.open[v] else { continue }
            let p = graph.coord(node: v), lat = (p.lat * 1e6).rounded() / 1e6, lon = (p.lon * 1e6).rounded() / 1e6
            guard let gi = (at..<line.count).first(where: { abs(line[$0][1] - lat) < 5e-7 && abs(line[$0][0] - lon) < 5e-7 }) else { continue }
            at = gi
            while measured < gi { along += dist((line[measured][1], line[measured][0]), (line[measured + 1][1], line[measured + 1][0])); measured += 1 }
            guard model.isHard(a, k), along - last >= LeftTurnModel.reachM else { continue }
            last = along
            let man = route.maneuvers.indices.first { route.maneuvers[$0].geometry_index == gi && route.maneuvers[$0].type != "depart" && route.maneuvers[$0].type != "arrive" }
            out.append(UnlitLeft(geometry_index: gi, location: Coordinate(lat: lat, lon: lon), maneuver_index: man, road: roadName(k) ?? "",
                                 from_road: roadName(a) ?? "", u_turn: graph.target(k) == graph.source(a) && graph.lengthM(k) == graph.lengthM(a)))
        }
        return out
    }

    private func marked(_ r: Route) -> Route { var x = r; x.unlit_lefts = unlitLefts(r); return x }

    /// The answer to a request whose second search was not made (a long trip with none to search around, or on a phone short of memory): the lefts
    /// are still listed.
    func leftsSkipped(_ resp: inout RouteResponse, _ req: RouteRequest) {
        guard let f = resp.route else { return }
        var first = marked(f)
        let n = first.unlit_lefts?.count ?? 0
        first.lefts = LeftsTradeoff(chosen: "unchanged", reason: n == 0 ? "none_on_route" : "low_memory", extra_s: 0, added_s: 0,
                                    cap_s: hardLeftParams.cap(fastest: f.duration_s), before: n, after: n)
        resp.route = first
        resp.routes = resp.routes.map { [first] + $0.dropFirst().map(marked) } ?? [first]
    }

    /// The route the request would get without the option, and, when that has hard lefts, one with fewer if there is one inside the cap.
    /// Runs under the request lock.
    func computeAvoidingLefts(_ req: RouteRequest, _ ctx: RequestContext) throws -> Computed {
        var plain = req
        plain.options?.no_hard_lefts = nil
        let calm = wantsCalm(plain)
        var base = try calm ? computeCalm(plain, ctx) : compute(plain, ctx)
        let p = hardLeftParams
        base.route = marked(base.route)
        base.routes = base.routes.map { [base.route] + $0.dropFirst().map(marked) }
        // What the cards compare with: the fastest route (with `calm`, the second of the answer when the first is the calmer one).
        let fastest = calm && base.route.tradeoff?.chosen == "calm" ? base.routes?.last ?? base.route : base.route
        let before = base.route.unlit_lefts?.count ?? 0, cap = p.cap(fastest: fastest.duration_s)
        func unchanged(_ reason: String) -> Computed {
            var out = base
            out.route.lefts = LeftsTradeoff(chosen: "unchanged", reason: reason, extra_s: max(base.route.duration_s - fastest.duration_s, 0), added_s: 0,
                                            cap_s: cap, before: before, after: before)
            if out.routes != nil { out.routes![0] = out.route }
            return out
        }
        guard before > 0 else { return unchanged("none_on_route") }
        guard fastest.duration_s <= p.max_fastest_s else { return unchanged("too_long") }
        var again = plain
        again.options?.alternatives = nil; again.options?.calm = nil
        var overCap = false
        for s in p.strengths {
            if ctx.cancelled { throw RouteError.cancelled }
            ctx.leftMs = Int64((p.penalty_s * s * 1000).rounded())
            // A Beginner keeps the calmer route's own costs while the lefts are taken out.
            ctx.calmScale = calm ? base.route.tradeoff?.strength : nil
            defer {
                ctx.leftMs = nil; ctx.calmScale = nil
                intersectionModel?.calmVariants = [:]; intersectionModel?.calmCostCache = []
            }
            var c = marked(try compute(again, ctx).route)
            if c.edge_ids == base.route.edge_ids { break }  // lighter costs will not change it either
            let after = c.unlit_lefts?.count ?? 0
            // A Beginner does not get a highway merge in exchange. More lefts at lights or onto small streets are what the switch asks for.
            guard after < before, !calm || HardCounts(c.hard_turns).merge <= HardCounts(base.route.hard_turns).merge else { continue }
            let added = c.duration_s - base.route.duration_s
            guard added <= cap else { overCap = true; continue }
            let extra = max(c.duration_s - fastest.duration_s, 0)
            c.lefts = LeftsTradeoff(chosen: "changed", reason: nil, extra_s: extra, added_s: max(added, 0), cap_s: cap, before: before, after: after)
            if var t = base.route.tradeoff, t.chosen == "calm" {  // the Beginner card's numbers, for this route
                t.route = HardCounts(c.hard_turns); t.fewer = t.fastest.minus(t.route); t.extra_s = extra
                t.summary = Self.summary(extra: c.duration_s - fastest.duration_s, fewer: t.fewer)
                c.tradeoff = t
            }
            var other = fastest
            other.tradeoff = nil; other.lefts = nil
            return Computed(route: c, routes: [c, other])
        }
        return unchanged(overCap ? "over_cap" : "no_better_route")
    }
}
