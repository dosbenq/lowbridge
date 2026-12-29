// "Arrive on the right side" (`options.arrive_curb_side`; docs/interfaces/curb-side.md).
//
// A destination beside a wide two-way road can be reached from either direction, and from one of them the driver has to turn across traffic to
// get to it. With the option on, when the route would arrive that way, the last stretch is searched again so that it comes from the other
// direction, and the result is kept only if it is a little longer at most and adds no U-turn, no hard left, no way onto a freeway and no cut
// through a parking lot.
//
// Only the last few kilometres are searched again, so the rest of the route is exactly what it would have been. Divided roads need nothing: each
// direction is its own one-way road, and the nearer one is the destination's side.
import Foundation

/// Set on a route whose last stretch was changed so that the destination is on the driver's side of the road.
public struct CurbArrival: Codable, Equatable {
    /// Seconds this takes over arriving from the other direction.
    public var extra_s: Double
}

public struct CurbParams: Codable, Equatable {
    /// The destination is this far from the middle of the road: nearer, it is on the road itself; farther, it is not reached from this road.
    public var min_offset_m = 6.0, max_offset_m = 120.0
    /// Nearer than this to either end of its stretch of road it is a corner, which side streets reach too.
    public var end_clearance_m = 20.0
    /// A road is wide when it is a trunk, primary or secondary road, or has at least this many lanes in both directions together.
    public var wide_lanes = 4
    /// A route shorter than this is left alone: the driver is as good as there.
    public var min_route_m = 400.0
    /// How much of the end of the route may change.
    public var window_m = 2500.0
    /// The most it may add: a quarter of the route's time, but never less than `min_cap_s` nor more than `max_cap_s` (a first guess, to be tuned).
    public var max_added_fraction = 0.25, min_cap_s = 60.0, max_cap_s = 120.0
    /// And never more than this much further: a long way round at speed is quick on paper and looks like a mistake.
    public var max_added_m = 1600.0
    /// What a hard left or a U-turn costs in the second search (never part of a reported time).
    public var penalty_s = 150.0
    public init() {}
    public func cap(time: Double) -> Double { min(max(max_added_fraction * time, min_cap_s), max_cap_s) }
}

/// The two directions of the road the destination is beside: arrive over `near` (destination on the driver's side), not over `far`.
struct CurbTarget: Equatable { var near: Int, far: Int }

extension Engine {
    func wantsCurbSide(_ req: RouteRequest) -> Bool {
        req.options?.arrive_curb_side == true && req.vehicle?.hgv != true && req.options?.intersection_costs != false
    }

    /// nil when the side does not matter or cannot be told: a one-way, narrow or minor road, a ramp, a roundabout, a corner, or a destination on the
    /// road itself or far from it. `snap`: where `destination` was snapped.
    func curbTarget(_ snap: Snap, _ destination: Coordinate) -> CurbTarget? {
        let p = curbParams, e = snap.edge
        guard snap.dist >= p.min_offset_m, snap.dist <= p.max_offset_m, let twin = graph.twin(e) else { return nil }
        let rc = graph.roadClass(e)
        guard graph.flags(e) & (EdgeFlag.link | EdgeFlag.roundabout | EdgeFlag.ferry) == 0, rc >= 1, rc <= 7 else { return nil }
        guard LeftTurnModel.big(graph, e) || (graph.laneCount(e) ?? 0) + (graph.laneCount(twin) ?? 0) >= p.wide_lanes else { return nil }
        let length = graph.lengthM(e), at = snap.frac * length
        guard at >= p.end_clearance_m, length - at >= p.end_clearance_m else { return nil }
        // The road's direction where the destination is, over some 30 m so one crooked shape point does not decide it.
        let part = cut(graph.shape(e), max(at - 15, 0) / length, min(at + 15, length) / length)
        let c = cos(destination.lat * .pi / 180)
        let a = xy(part[0], c), b = xy(part[part.count - 1], c), here = xy(snap.point, c), d = xy((destination.lat, destination.lon), c)
        let ux = b.x - a.x, uy = b.y - a.y, len = hypot(ux, uy)
        guard len >= 1 else { return nil }
        let left = (ux * (d.y - here.y) - uy * (d.x - here.x)) / len  // metres to the left of travel along e
        guard abs(left) >= p.min_offset_m else { return nil }
        return (left < 0) == intersections.rightHand ? CurbTarget(near: e, far: twin) : CurbTarget(near: twin, far: e)
    }

    /// What must not grow when the end of a route is changed: U-turns, hard lefts, turns into service roads and ways onto a freeway.
    func curbCosts(_ edges: ArraySlice<Int>) -> (uTurns: Int, lefts: Int, service: Int, freeway: Int) {
        let model = intersections.leftTurns
        var out = (uTurns: 0, lefts: 0, service: 0, freeway: 0)
        // a motorway, or a motorway or trunk ramp
        func freeway(_ e: Int) -> Bool { graph.roadClass(e) == 0 || graph.flags(e) & EdgeFlag.link != 0 && graph.roadClass(e) <= 1 }
        for (a, k) in zip(edges, edges.dropFirst()) {
            if graph.target(k) == graph.source(a) && graph.lengthM(k) == graph.lengthM(a) { out.uTurns += 1 }
            else if model.isHard(a, k) { out.lefts += 1 }
            if graph.roadClass(k) >= 8 && graph.roadClass(a) < 8 { out.service += 1 }
            if freeway(k) && !freeway(a) { out.freeway += 1 }
        }
        return out
    }

    /// `route` with its last stretch changed to arrive over `target.near`, when it arrives over `target.far` and there is such a way inside the
    /// limits; nil to keep it as it is. `o`: what found it. `time`: the ordinary travel time of a path in ms. `startCost`, `endCost`: the search's
    /// cost of the partial first edge and of the partial last edge.
    func arrivingAtCurb(_ route: SearchResult, _ target: CurbTarget, _ o: SearchOptions, time: ([Int]) -> Int64,
                        startCost: (Int) -> Int64, endCost: (Int) -> Int64) -> (result: SearchResult, extra_s: Double)? {
        let p = curbParams, ids = route.edges
        guard ids.count > 1, ids.last == target.far, !o.blocked.contains(UInt32(target.near)), let turns = o.turns else { return nil }
        let length = ids.reduce(0.0) { $0 + graph.lengthM($1) }
        guard length >= p.min_route_m else { return nil }
        // Where to search from again: an edge of the route at least the window back, that the car has not yet passed the destination on, and that
        // no turn restriction runs into (so the two halves join legally).
        var from = ids.count - 1, back = 0.0
        while from > 0 && (back < p.window_m || ids[from] == target.far || graph.restricted[graph.source(ids[from])]) {
            back += graph.lengthM(ids[from]); from -= 1
        }
        let seed = ids[from]
        guard seed != target.far else { return nil }  // already on the last stretch of road: too late to say go round
        var again = o
        again.blocked.insert(UInt32(target.far))  // neither arriving that way nor driving past and coming back
        again.turns = turns.avoidingLefts(intersections.leftTurns, ms: Int64(p.penalty_s * 1000))
        guard let tail = router.search(fromEdges: [(seed, from == 0 ? startCost(seed) : 0)], toEdges: [(target.near, endCost(target.near))],
                                       fromNodes: [], toNodes: [], again) else { return nil }
        let joined = Array(ids[..<from]) + tail.edges
        let ms = time(joined), before = time(ids)
        let added = Double(ms - before) / 1000
        func metres(_ e: ArraySlice<Int>) -> Double { e.reduce(0) { $0 + graph.lengthM($1) } }
        guard added <= p.cap(time: Double(before) / 1000), metres(joined[from...]) - metres(ids[from...]) <= p.max_added_m else { return nil }
        let was = curbCosts(ids[from...]), now = curbCosts(joined[from...])
        guard now.uTurns <= was.uTurns, now.lefts <= was.lefts, now.service <= was.service, now.freeway <= was.freeway else { return nil }
        return (SearchResult(costMs: ms, edges: joined, settled: route.settled), (max(added, 0) * 1000).rounded() / 1000)
    }
}
