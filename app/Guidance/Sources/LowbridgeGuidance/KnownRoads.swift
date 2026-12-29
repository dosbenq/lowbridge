// The turns on a route that the driver takes all the time, from the junction counts kept on the phone (`DrivingHistory`). The voice
// says less there (`VoicePrompter.guide(known:)`). A turn the driver usually does not take at that junction is never one of them, so
// a route that leaves their usual way is told in full.
import Foundation
import LowbridgeEngine

public enum KnownRoads {
    /// Taken at least this often, coming from the same side…
    public static let minVisits = 5.0
    /// …and nearly always this way.
    public static let minShare = 0.8
    /// Turns that can be said short. A roundabout keeps its exit count, a U-turn and an arrival are not routine.
    static let types: Set<String> = ["turn", "keep", "fork", "on_ramp", "off_ramp"]
    static let atNode_m = 2.0  // a maneuver's point is its junction, rounded to 6 decimals

    /// Indices into `route.maneuvers` of the turns the driver knows. Empty without history, or when `g` is not the graph the
    /// route's `edge_ids` belong to.
    public static func turns(_ route: Route, graph g: Graph, history: DrivingHistory) -> Set<Int> {
        guard !history.isEmpty, let edges = route.edge_ids, edges.count > 1, edges.allSatisfy({ $0 >= 0 && $0 < g.edgeCount }) else { return [] }
        var out = Set<Int>(), from = 0
        for (k, m) in route.maneuvers.enumerated() where types.contains(m.type) {
            let at = GeoPoint(latitude: m.location.lat, longitude: m.location.lon)
            // The first junction from here on that is at the maneuver's point. None (a turn that is not at a node): left unknown.
            guard let i = (from..<edges.count - 1).first(where: { i in
                let n = g.coord(node: g.target(edges[i]))
                return abs(n.lat - at.latitude) < 1e-4 && RouteTracker.meters(GeoPoint(latitude: n.lat, longitude: n.lon), at) <= atNode_m
            }) else { continue }
            from = i + 1
            guard let c = g.junctionChoice(from: edges[i], to: edges[i + 1]), let n = history.counts(context: c.context), let taken = n[c.choice],
                  taken >= minVisits, taken >= minShare * n.values.reduce(0, +) else { continue }
            out.insert(k)
        }
        return out
    }
}
