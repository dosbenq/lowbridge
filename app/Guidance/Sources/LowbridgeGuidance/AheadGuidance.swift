import Foundation
import LowbridgeEngine
@_exported import LowbridgeHorizon

/// Runs the horizon beside guidance and publishes `state`, "what's ahead" (LB-047), for the speed-limit badge, the warning chip
/// and a future CarPlay cluster. It only reads: guidance does not depend on it. One call per fix, with the road the matcher
/// already chose (it never matches again); a new `routeID` sets the route on the horizon.
public final class AheadGuidance {
    public let horizon: Horizon
    public private(set) var feed = AheadFeed()
    public var state: AheadState { feed.state }
    private var routeID: Int?

    public init(graph: Graph, units: String = "imperial") { horizon = Horizon(graph: graph, units: units) }

    public func update(route: Route?, routeID id: Int, vehicle: Vehicle?, fix: GPSFix, road: RoadMatch?) {
        var msgs: [HorizonMessage] = []
        if id != routeID {
            routeID = id
            horizon.vehicle = vehicle
            msgs += horizon.setRoute(route.flatMap(HorizonRoute.init))
        }
        let speed = fix.speed_mps.map { max($0, 0) } ?? 0, course = fix.course_deg.flatMap { $0 >= 0 && speed > 1 ? $0 : nil }
        msgs += horizon.update(fix: MatchedFix(edge: road?.edge, edge_offset_m: road.map { $0.frac * horizon.graph.lengthM($0.edge) } ?? 0, heading_deg: course,
                                               speed_mps: speed, time: Date(timeIntervalSinceReferenceDate: fix.time_s), lat: road?.lat, lon: road?.lon,
                                               accuracy_m: road?.distance_m))
        do { try feed.apply(msgs) } catch {
            feed = AheadFeed()  // a gap or a bad message: start over from a reset
            _ = try? feed.apply(horizon.resync())
        }
    }
}
