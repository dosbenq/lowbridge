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
    private var learning = false  // the last history given was not empty

    public init(graph: Graph, units: String = "imperial") { horizon = Horizon(graph: graph, units: units) }

    /// `history` is the driver's learned junction choices (LB-048, #171), given at every fix by the app from its shared store
    /// (nil: none, as before). It is blended into the branch probabilities of the paths the horizon builds from now on, in
    /// free drive (a route is the main path whatever the history says). When it goes from something to empty (the driver
    /// cleared it) the horizon is rebuilt at once from the current fix, so the old probabilities do not linger; other changes
    /// show in paths built later (the next turn, the next junction, a new route).
    public func update(route: Route?, routeID id: Int, vehicle: Vehicle?, fix: GPSFix, road: RoadMatch?, history: DrivingHistory? = nil) {
        var msgs: [HorizonMessage] = []
        horizon.history = history
        let wasLearning = learning
        learning = !(history?.isEmpty ?? true)
        if id != routeID {
            routeID = id
            horizon.vehicle = vehicle
            msgs += horizon.setRoute(route.flatMap(HorizonRoute.init))
        }
        let speed = fix.speed_mps.map { max($0, 0) } ?? 0, course = fix.course_deg.flatMap { $0 >= 0 && speed > 1 ? $0 : nil }
        msgs += horizon.update(fix: MatchedFix(edge: road?.edge, edge_offset_m: road.map { $0.frac * horizon.graph.lengthM($0.edge) } ?? 0, heading_deg: course,
                                               speed_mps: speed, time: Date(timeIntervalSinceReferenceDate: fix.time_s), lat: road?.lat, lon: road?.lon,
                                               accuracy_m: road?.distance_m))
        if wasLearning && !learning { msgs += horizon.resync() }  // cleared: rebuild with the rules alone
        do { try feed.apply(msgs) } catch {
            feed = AheadFeed()  // a gap or a bad message: start over from a reset
            _ = try? feed.apply(horizon.resync())
        }
    }
}
