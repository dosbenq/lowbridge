// "Prefer my usual roads" (`options.usual`, route.md, docs/interfaces/usual-ways.md).
//
// The request carries the way the driver usually leaves the junctions they know (from the history kept on the phone). The engine routes
// as usual; only when that route leaves a known junction some other way does it search again with a cost on doing so. The result is
// kept only if it is at most a few minutes slower and the part that differs is nearly all road the driver usually takes. The fastest
// route is returned beside it. The cost steers the choice only: every reported time is the ordinary model's.
import Foundation

/// What preferring the usual roads cost (on the first route, when it is not the fastest).
public struct UsualTradeoff: Codable, Equatable {
    /// Seconds the first route takes over the fastest, the most it may, and the fastest route's time.
    public var extra_s: Double, cap_s: Double, fastest_duration_s: Double
}

public struct UsualParams {
    /// Seconds the search adds for leaving a known junction another way than usual, at full strength; never part of a reported time.
    public var penalty_s = 600.0
    /// Strengths tried in order; the first route that passes wins.
    public var strengths = [1.0, 0.35]
    /// The usual way may take at most this share of the fastest time longer, but never less than `min_cap_s` nor more than `max_cap_s`.
    public var max_extra_fraction = 0.15, min_cap_s = 120.0, max_cap_s = 300.0
    /// Of the junctions on the part that differs from the fastest route, at least this share is left the usual way, and at least
    /// `min_junctions` of them. This keeps out a detour made only to get round a cost: that one runs over roads the driver does not know.
    public var min_share = 0.8, min_junctions = 3
    /// Ends farther apart than this are left to the fastest route: habits are about everyday drives.
    public var max_trip_m = 100_000.0
    public init() {}
    public func cap(fastest: Double) -> Double { min(max(max_extra_fraction * fastest, min_cap_s), max_cap_s) }
}

/// The usual ways found on one graph: by the edge the car arrives on, the edge it usually leaves on.
final class UsualTurns {
    let next: [Int: Int]
    /// By node: a usual way starts here (the search's quick test).
    let at: UnsafeMutablePointer<Bool>
    private let g: Graph

    /// `ways`: junction context -> usual choice (`historyContext`, `historyChoice`).
    init(_ g: Graph, _ ways: [String: String]) {
        self.g = g
        let flags = UnsafeMutablePointer<Bool>.allocate(capacity: max(g.nodeCount, 1))
        flags.initialize(repeating: false, count: max(g.nodeCount, 1))
        at = flags
        var byNode: [UInt64: [(way: UInt64, sector: Int, choice: String)]] = [:]
        for (context, choice) in ways {
            let p = context.split(separator: "/")
            guard p.count == 3, let node = UInt64(p[0]), let way = UInt64(p[1]), let sector = Int(p[2]) else { continue }
            byNode[node, default: []].append((way, sector, choice))
        }
        var next: [Int: Int] = [:]
        for v in 0..<g.nodeCount {
            guard let osm = g.nodeOsmId(v), let rows = byNode[osm] else { continue }
            for j in Int(g.revFirst[v])..<Int(g.revFirst[v + 1]) {
                let a = Int(g.revEdge[j]), way = g.wayId(a)
                guard rows.contains(where: { $0.way == way }) else { continue }
                let sector = g.historySector(a, end: true)
                guard let row = rows.first(where: { $0.way == way && $0.sector == sector }),
                      let k = g.outEdges(v).first(where: { g.historyChoice($0) == row.choice }) else { continue }
                next[a] = k
                flags[v] = true
            }
        }
        self.next = next
    }

    deinit { at.deallocate() }

    /// Edge k leaves the end of a some other way than usual.
    @inline(__always) func leaves(_ a: Int, _ k: Int) -> Bool { next[a].map { $0 != k } ?? false }

    /// How many known junctions a route leaves another way than usual.
    func departures(_ route: [Int]) -> Int { zip(route, route.dropFirst()).reduce(0) { $0 + (leaves($1.0, $1.1) ? 1 : 0) } }

    /// How many times a route turns back the way it came.
    func uTurns(_ route: [Int]) -> Int { zip(route, route.dropFirst()).reduce(0) { $0 + (g.twin($1.0) == $1.1 ? 1 : 0) } }

    /// Over the junction crossings of `route` that `other` does not make: how many there are, and how many are the usual way.
    func differing(_ route: [Int], from other: [Int]) -> (junctions: Int, usual: Int) {
        struct Turn: Hashable { let a, b: Int }
        let seen = Set(zip(other, other.dropFirst()).map { Turn(a: $0.0, b: $0.1) })
        var n = 0, hit = 0
        for (a, b) in zip(route, route.dropFirst()) where !seen.contains(Turn(a: a, b: b)) {
            let back = g.twin(a)
            guard g.outEdges(g.target(a)).filter({ $0 != back }).count >= 2 else { continue }  // not a junction
            n += 1
            if next[a] == b { hit += 1 }
        }
        return (n, hit)
    }
}

extension IntersectionModel {
    /// This model with a cost on leaving a known junction another way than usual.
    func preferring(_ usual: UsualTurns, ms: Int64) -> IntersectionModel {
        var c = calm ?? CalmTurnCosts(mergeMs: 0, largeMs: 0)
        c.usualMs = ms; c.usual = usual
        return IntersectionModel(calmOf: self, params: params, calm: c)
    }
}

extension Engine {
    func wantsUsualWays(_ req: RouteRequest) -> Bool {
        guard let o = req.options, o.usual?.isEmpty == false, o.calm != true, o.no_hard_lefts != true, o.intersection_costs != false,
              req.vehicle?.hgv != true else { return false }
        return dist((req.origin.lat, req.origin.lon), (req.destination.lat, req.destination.lon)) <= usualParams.max_trip_m
    }

    /// `resp` holds the route the request gets without the option. When that leaves a known junction another way than usual, and there
    /// is a route on the driver's roads that is not much slower, it goes first and the fastest after it. Runs under the request lock.
    func preferUsualWays(_ resp: inout RouteResponse, _ req: RouteRequest, _ ctx: RequestContext) {
        guard let fast = resp.route, let ids = fast.edge_ids, let ways = req.options?.usual else { return }
        // A look along the route first: most trips already go the usual way, and finding the habits on the whole graph is not free.
        let leaves = zip(ids, ids.dropFirst()).contains { a, b in graph.historyContext(a).flatMap { ways[$0] }.map { $0 != graph.historyChoice(b) } ?? false }
        guard leaves else { return }
        let turns = UsualTurns(graph, ways), before = turns.departures(ids), p = usualParams
        guard before > 0 else { return }
        var again = req
        again.options?.usual = nil; again.options?.alternatives = nil
        let cap = p.cap(fastest: fast.duration_s)
        for s in p.strengths {
            if ctx.cancelled { return }  // the route already found stands
            ctx.usual = (turns, Int64(p.penalty_s * s * 1000))
            defer { ctx.usual = nil }
            guard var c = try? compute(again, ctx).route, let found = c.edge_ids else { return }
            if found == ids { break }  // a lighter cost will not change it either
            let part = turns.differing(found, from: ids), extra = c.duration_s - fast.duration_s
            guard turns.departures(found) < before, turns.uTurns(found) <= turns.uTurns(ids), extra <= cap,
                  part.junctions >= p.min_junctions, Double(part.usual) >= p.min_share * Double(part.junctions) else { continue }
            c.usual = UsualTradeoff(extra_s: max(extra, 0), cap_s: cap, fastest_duration_s: fast.duration_s)
            resp.route = c
            resp.routes = [c, fast]
            return
        }
    }
}
