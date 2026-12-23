// Live traffic overlay (LB-199, docs/interfaces/traffic.md). A request may carry live speeds for some edges (a percent of free
// flow) and traffic closures. They are applied on top of whatever cost model the request uses (base, learned, intersection
// costs), for this request only: the graph and every cached weight table stay untouched, so the same request with the same
// overlay always gives the same route, and a request without one is answered exactly as before.
//
// Costing (traffic.md): time = typical time x 100 / rel_pct for a covered edge, never less than the typical time. Junction delays
// at the end of an edge (TurnCosts.swift) are not scaled. Age: up to 10 min the overlay is used as is; from 10 to 30 min it
// blends linearly towards typical speeds; older, it is dropped (`traffic_stale`). A closure is not a ban (the route may still
// start or end on it, or need it): it costs a 10 hour search penalty, which is not travel time, and a route that still uses
// it gets a `traffic_closure` warning.
//
// The route's `duration_s` includes the traffic; its maneuvers keep typical durations, and `route.traffic` says how much of
// `duration_s` is traffic and where along the route it sits, so the app can add the delay still ahead to its arrival time
// (LB-053 hook) and let it fade as the data ages.
import Foundation

/// Live speeds for one request, built by `Engine.trafficOverlay` (TrafficMatch.swift) or by the caller. Edge ids are those of
/// the graph the engine has loaded; `graph_built_at`, when given, must match its `meta.graph.built_at` or the overlay is ignored.
public struct TrafficOverlay: Codable, Equatable {
    /// [edge id, current speed as a percent of free flow, 1 to 100]. Later entries for the same edge win.
    public var edges: [[Int]]
    /// Edge ids closed to traffic.
    public var closed: [Int]?
    /// Age of the observation when the route is asked for, seconds (the caller's clock, so the engine itself reads no clock).
    public var age_s: Double
    /// When the speeds were observed (ISO 8601). With `departure_time` more than 60 min later the overlay is ignored.
    public var observed_at: String?
    public var graph_built_at: String?
    /// Who supplied the speeds, for attribution (e.g. "TomTom").
    public var source: String?
    public init(edges: [[Int]], closed: [Int]? = nil, age_s: Double = 0, observed_at: String? = nil, graph_built_at: String? = nil, source: String? = nil) {
        self.edges = edges; self.closed = closed; self.age_s = age_s; self.observed_at = observed_at; self.graph_built_at = graph_built_at; self.source = source
    }
}

/// `route.traffic`: how much of `duration_s` is live traffic, and where.
public struct RouteTraffic: Codable, Equatable {
    /// Seconds `duration_s` is above the same route at typical speeds.
    public var delay_s: Double
    /// `duration_s - delay_s`: the route at typical speeds (what its maneuvers add up to, plus turn costs and any trip constant).
    public var typical_s: Double
    /// [metres from the route start, delay accumulated up to there in seconds], at the end of every stretch that adds delay;
    /// starts at [0, 0], ends at delay_s. Delay ahead of a point = delay_s minus the value interpolated at its distance.
    public var profile: [[Double]]
    /// Route metres with a live speed (slower than typical or not).
    public var covered_m: Double
    /// Traffic-closed edges the route still uses.
    public var closed_edges: Int
    public var age_s: Double
    public var source: String?
    public init(delay_s: Double, typical_s: Double, profile: [[Double]], covered_m: Double, closed_edges: Int, age_s: Double, source: String?) {
        self.delay_s = delay_s; self.typical_s = typical_s; self.profile = profile; self.covered_m = covered_m; self.closed_edges = closed_edges; self.age_s = age_s; self.source = source
    }
}

/// What applying an overlay did, kept on the request context.
final class TrafficApplied {
    var status: String  // "live", "stale", "ignored"
    var warning: Warning?
    var typical: EdgeCosts?, live: EdgeCosts?  // set when applied
    var closed = Set<Int>(), covered = Set<Int>()  // edges with a live speed (covered) and closed
    var overlay: TrafficOverlay
    init(status: String, warning: Warning? = nil, overlay: TrafficOverlay) { self.status = status; self.warning = warning; self.overlay = overlay }
}

extension Engine {
    public static let trafficFreshS = 600.0, trafficDropS = 1800.0, trafficFutureS = 3600.0
    static let closurePenaltyMs: UInt32 = 36_000_000  // 10 h

    /// Weight of fresh live data at `age` seconds: 1 up to 10 min, linear to 0 at 30 min.
    public static func trafficFreshness(age_s: Double) -> Double {
        age_s <= trafficFreshS ? 1 : max(0, (trafficDropS - age_s) / (trafficDropS - trafficFreshS))
    }

    /// Free-flow time x this factor for an edge at `pct` percent of free flow.
    static func trafficFactor(pct: Int) -> Double { 100 / Double(min(max(pct, 1), 100)) }

    /// Puts the overlay into `o.costs` (and `o.searchCosts` for closures and avoid penalties). Called by `searchSetup` after the
    /// cost model and avoid penalties are chosen.
    func applyTraffic(_ t: TrafficOverlay, _ req: RouteRequest, _ o: inout SearchOptions, _ ctx: RequestContext) {
        func skip(_ status: String, _ msg: String) {
            ctx.traffic = TrafficApplied(status: status, warning: Warning(code: status == "stale" ? "traffic_stale" : "traffic_ignored", message: msg), overlay: t)
        }
        if let b = t.graph_built_at, b != info.built_at { return skip("ignored", "Live traffic was for another map version; typical speeds used") }
        if !(t.age_s >= 0) { return skip("ignored", "Live traffic has no valid age; typical speeds used") }
        if t.age_s > Self.trafficDropS { return skip("stale", "Live traffic is over 30 minutes old; typical speeds used") }
        if let s = t.observed_at, let dep = req.departure_time {  // a future trip: live flow says nothing about it
            let f = ISO8601DateFormatter()
            if let a = f.date(from: s), let d = f.date(from: dep), d.timeIntervalSince(a) > Self.trafficFutureS {
                return skip("ignored", "Departure is over an hour after the live traffic; typical speeds used")
            }
        }
        let g = graph, m = g.edgeCount, fresh = Self.trafficFreshness(age_s: t.age_s)
        let base = o.costs ?? EdgeCosts(wt: g.wt, revW: g.revW, band: "base", tripConstantS: 0)
        var wt = base.wt, revW = base.revW
        var sWt = o.searchCosts?.wt, sRev = o.searchCosts?.revW
        @inline(__always) func setRev(_ e: Int, _ v: UInt32, _ arr: inout [UInt32]) {
            let u = Int(g.tgt[e])
            for j in Int(g.revFirst[u])..<Int(g.revFirst[u + 1]) where Int(g.revEdge[j]) == e { arr[j] = v }
        }
        var speed: [Int: Int] = [:]
        for p in t.edges where p.count >= 2 && p[0] >= 0 && p[0] < m { speed[p[0]] = p[1] }
        var cWt = o.choice?.wt, cRev = o.choice?.revW  // heavy trucks: the times their route is chosen by
        for e in speed.keys.sorted() {
            let old = base.wt[e], d = min(base.endDelayMs[e] ?? 0, old)
            let f = Self.trafficFactor(pct: speed[e]!)
            if let c = o.choice {  // the live share applies to those times themselves (LB-199): they hold no usual slowdown of the hour
                let was = c.wt[e], cd = min(c.endDelayMs[e] ?? 0, was)
                let now = UInt32(min((Double(was - cd) * (1 + (f - 1) * fresh)).rounded() + Double(cd), Double(UInt32.max / 4)))
                if now > was {
                    cWt![e] = now; setRev(e, now, &cRev!)
                    let s = UInt32(min((Double(sWt![e]) * Double(now) / Double(max(was, 1))).rounded(), Double(UInt32.max / 4)))  // with any avoid penalty
                    sWt![e] = s; setRev(e, s, &sRev!)
                }
            }
            // The live speed is a share of free flow; the typical time may already hold the usual slowdown of this hour (NAV-3), which must not count twice.
            // Data that ages fades to the typical time.
            let typical = Double(old - d), live = min(base.freeMs?(e) ?? typical, typical) * f
            let new = UInt32(min((typical + max(live - typical, 0) * fresh).rounded() + Double(d), Double(UInt32.max / 4)))
            guard new > old else { continue }
            wt[e] = new; setRev(e, new, &revW)
            if sWt != nil && o.choice == nil {  // avoid penalties scale with the edge: the search keeps the same preference
                let s = UInt32(min((Double(sWt![e]) * Double(new) / Double(max(old, 1))).rounded(), Double(UInt32.max / 4)))
                sWt![e] = s; setRev(e, s, &sRev!)
            }
        }
        let live = EdgeCosts(wt: wt, revW: revW, band: base.band, tripConstantS: base.tripConstantS, endDelayMs: base.endDelayMs)
        let applied = TrafficApplied(status: "live", overlay: t)
        applied.closed = Set((t.closed ?? []).filter { $0 >= 0 && $0 < m })
        if !applied.closed.isEmpty {
            if sWt == nil { sWt = wt; sRev = revW }
            for e in applied.closed.sorted() {
                let s = sWt![e] &+ Self.closurePenaltyMs
                sWt![e] = s; setRev(e, s, &sRev!)
            }
        }
        if let s = sWt, let r = sRev {
            o.searchCosts = EdgeCosts(wt: s, revW: r, band: base.band, tripConstantS: base.tripConstantS, endDelayMs: base.endDelayMs)
        }
        // The A* bound of the turn search (SearchTurns.swift) is cached by weight-table identity. Live speeds only slow edges, so
        // the typical table's bound holds; seeding it here also replaces any stale entry left at a reused address.
        if let tm = o.turns, let c = o.costs {
            if let prev = ctx.traffic?.live { tm.vmaxCache[prev.id] = nil }  // an earlier leg of a trip with stops
            tm.vmaxCache[live.id] = tm.vmax(c)
        }
        if let c = o.choice, let w = cWt, let r = cRev { o.choice = EdgeCosts(wt: w, revW: r, band: c.band, tripConstantS: c.tripConstantS, endDelayMs: c.endDelayMs) }
        o.costs = live
        applied.typical = base; applied.live = live; applied.covered = Set(speed.keys)
        ctx.traffic = applied
    }

    /// Fills `route.traffic` and the traffic warnings on every route of the response, and `meta.traffic`.
    func annotateTraffic(_ resp: inout RouteResponse, _ ctx: RequestContext) {
        guard let t = ctx.traffic else { return }
        resp.meta.traffic = t.status
        if let tm = intersectionModel, let l = t.live { tm.vmaxCache[l.id] = nil }
        func annotate(_ r: inout Route) {
            if let w = t.warning { r.warnings.append(w); return }
            guard let typ = t.typical, let live = t.live, let ids = r.edge_ids, !ids.isEmpty else { return }
            let g = graph
            var along = 0.0, cum: Int64 = 0, covered = 0.0, closedUsed = 0
            var profile: [[Double]] = [[0, 0]]
            for (i, e) in ids.enumerated() {
                let len = g.lengthM(e)
                let a = i == 0 && len > 0 ? min(max((r.start_offset_m ?? 0) / len, 0), 1) : 0
                var part = len * (1 - a)
                if i == ids.count - 1 { part = min(max(r.distance_m - along, 0), part) }
                let b = len > 0 ? a + part / len : 1
                let d = live.partMs(e, a, b) - typ.partMs(e, a, b)
                along += part
                if t.covered.contains(e) { covered += part }
                if t.closed.contains(e) { closedUsed += 1 }
                if d > 0 { cum += d; profile.append([(along * 10).rounded() / 10, Double(cum) / 1000]) }
            }
            let delay = Double(cum) / 1000
            r.traffic = RouteTraffic(delay_s: delay, typical_s: ((r.duration_s - delay) * 1000).rounded() / 1000, profile: profile,
                                     covered_m: (covered * 10).rounded() / 10, closed_edges: closedUsed, age_s: t.overlay.age_s, source: t.overlay.source)
            if closedUsed > 0 {
                r.warnings.append(Warning(code: "traffic_closure", message: "The route uses a road reported closed by live traffic"))
            }
        }
        if resp.route != nil { annotate(&resp.route!) }
        if resp.routes != nil { for i in resp.routes!.indices { annotate(&resp.routes![i]) } }
    }
}
