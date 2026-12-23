// What is left of a route, costed the way a new request would cost it (NAV-2). The traffic rerouter compares the route being driven with the
// best route from the car's position under the same live speeds; both numbers must come from the same cost model, so this is the search's own
// costing (cost model, intersection costs, the request's traffic overlay) applied to a path that is already known, not a second estimate.
// Also: moving an overlay between two graphs that share OSM ways (a stitched graph is rebuilt for a new trip and its edge numbers change).
import Foundation

/// The rest of a route at the speeds of one request.
public struct RemainingTime: Equatable {
    /// Seconds from the car's place to the end of the route, with live speeds when the request's overlay applied.
    public var duration_s: Double
    /// The same stretch at typical speeds (equal to `duration_s` without a live overlay).
    public var typical_s: Double
    /// Edges still to drive that the overlay closes.
    public var closedAhead: Int
    /// Metres of the stretch that have a live speed.
    public var covered_m: Double
    public var delay_s: Double { duration_s - typical_s }
    public init(duration_s: Double, typical_s: Double, closedAhead: Int = 0, covered_m: Double = 0) {
        self.duration_s = duration_s; self.typical_s = typical_s; self.closedAhead = closedAhead; self.covered_m = covered_m
    }
}

extension Engine {
    /// Time to drive `route` from `along_m` metres after its start to its end under `req`'s costs and overlay (`req.traffic`, vehicle,
    /// cost model). Edge ids must be this graph's. nil: the route has no edge ids, or the request is not valid.
    public func remaining(of route: Route, from along_m: Double, request req: RouteRequest) -> RemainingTime? {
        guard let ids = route.edge_ids, !ids.isEmpty else { return nil }
        requestLock.lock(); defer { requestLock.unlock() }
        let ctx = RequestContext(cancel: nil)
        guard let (dep, _, cm) = try? checkedOptions(req, at: nil), let setup = try? searchSetup(req, ctx, departure: dep, cm: cm, at: nil) else { return nil }
        let g = graph, o = setup.o
        let live = o.costs ?? EdgeCosts(wt: g.wt, revW: g.revW, band: "base", tripConstantS: 0)
        let typical = ctx.traffic?.typical ?? live
        // Where each edge starts on the route's own distance scale: the route begins `start_offset_m` into its first edge.
        var start = [Double](), c = -(route.start_offset_m ?? 0)
        for e in ids { start.append(c); c += g.lengthM(e) }
        let last = ids.count - 1
        var k = 0
        while k < last && start[k + 1] <= along_m { k += 1 }
        func frac(_ i: Int, _ at: Double) -> Double { let l = g.lengthM(ids[i]); return l > 0 ? min(max((at - start[i]) / l, 0), 1) : 0 }
        let a0 = frac(k, along_m), bEnd = frac(last, route.distance_m)
        let tail = Array(ids[k...])
        let turns = o.turns?.pathTurns(tail)
        var liveMs: Int64 = 0, typMs: Int64 = 0, covered = 0.0, closed = 0
        for (j, e) in tail.enumerated() {
            let a = j == 0 ? a0 : 0, b = (k + j == last) ? max(bEnd, a) : 1
            liveMs += live.partMs(e, a, b) + (turns?[j] ?? 0)
            typMs += typical.partMs(e, a, b) + (turns?[j] ?? 0)
            if ctx.traffic?.covered.contains(e) == true { covered += g.lengthM(e) * (b - a) }
            if ctx.traffic?.closed.contains(e) == true { closed += 1 }
        }
        return RemainingTime(duration_s: Double(liveMs) / 1000 + live.tripConstantS, typical_s: Double(typMs) / 1000 + typical.tripConstantS,
                             closedAhead: closed, covered_m: covered)
    }

    /// `overlay`, made for the graph `from`, as an overlay for this graph: every edge is looked up by (OSM way, source node, target node).
    /// An edge of the old graph with no counterpart here is dropped; a key that repeats on this graph (0.3% on North Carolina) covers all of
    /// its edges. Needs both graphs to carry node OSM ids (cells joins do). The overlay keeps its age and source.
    public func translate(_ overlay: TrafficOverlay, from other: Engine) -> TrafficOverlay {
        let og = other.graph, g = graph
        struct Key: Hashable { var way: UInt64, s: UInt64, t: UInt64 }
        func key(_ gr: Graph, _ e: Int) -> Key? {
            guard let s = gr.nodeOsmId(gr.source(e)), let t = gr.nodeOsmId(gr.target(e)) else { return nil }
            return Key(way: gr.wayId(e), s: s, t: t)
        }
        var wanted: [Key: Int] = [:]  // old key -> percent (a closure is a separate list)
        var oldEdges: [Int: Key] = [:]
        for p in overlay.edges where p.count >= 2 && p[0] >= 0 && p[0] < og.edgeCount { if let k = key(og, p[0]) { wanted[k] = p[1]; oldEdges[p[0]] = k } }
        var closedKeys = Set<Key>()
        for e in overlay.closed ?? [] where e >= 0 && e < og.edgeCount { if let k = key(og, e) { closedKeys.insert(k) } }
        var edges: [[Int]] = [], closed: [Int] = []
        if !wanted.isEmpty || !closedKeys.isEmpty {
            for e in 0..<g.edgeCount {
                guard let k = key(g, e) else { continue }
                if let pct = wanted[k] { edges.append([e, pct]) }
                if closedKeys.contains(k) { closed.append(e) }
            }
        }
        var out = overlay
        out.edges = edges; out.closed = closed.isEmpty ? nil : closed
        out.graph_built_at = info.built_at.isEmpty ? nil : info.built_at
        return out
    }
}
