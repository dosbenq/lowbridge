import Foundation
import LowbridgeEngine

/// One fix of guidance with map matching (LB-049).
public struct MatchedProgress {
    public var progress: GuidanceProgress
    public var road: RoadMatch?  // the road the matcher puts the car on; nil when no road is near (or no matcher)
    public var onRoute: Bool?    // that road is the route here; nil when there is no road to judge by
    /// What to feed `OffRouteDetector`: 0 on the route, infinity while deviating on another road, otherwise the raw offset.
    public var offRouteOffset_m: Double
}

/// `RouteTracker` behind the map matcher: each fix is matched to a road first. On the route, the matched point
/// (not the raw fix) is snapped, so noise cannot pull progress onto a parallel or crossing stretch. On another road
/// (a parallel service road, a missed exit) the car is deviating even when that road is closer than 40 m.
/// Without a matcher, or with no road near, it behaves like `RouteTracker` with the raw fix.
public struct MatchedRouteTracker {
    public private(set) var tracker: RouteTracker
    public let matcher: MapMatcher?  // shared across reroutes: its state follows the car, not the route
    public var tolerance_m = 5.0, tolerance_deg = 45.0  // matched point to route line, edge to route direction
    public var gate = DeviationGate()  // when fixes on another road count as a deviation (LB-106)
    /// NAV-14: a resumed trip places the car anywhere on the route at its first fix instead of near the start.
    public var seekOnFirstFix = false
    /// Stops of this route already made when the trip was saved: the first fix is looked for only past them.
    public var stopsMade = 0

    public init(route: Route, line: [GeoPoint], matcher: MapMatcher?) {
        tracker = RouteTracker(route: route, line: line)
        self.matcher = matcher
    }

    public mutating func update(_ fix: GPSFix) -> MatchedProgress? {
        let raw = GeoPoint(latitude: fix.lat, longitude: fix.lon)
        if seekOnFirstFix { tracker.seek(near: raw, after: stopsMade); seekOnFirstFix = false }
        guard let road = matcher?.update(fix) else {
            gate.reset()
            return tracker.update(raw).map { MatchedProgress(progress: $0, offRouteOffset_m: $0.offset_m) }
        }
        var t = tracker
        if var p = t.update(GeoPoint(latitude: road.lat, longitude: road.lon)), p.offset_m <= tolerance_m,
           MapMatcher.angle(p.bearing, road.bearing_deg) <= tolerance_deg {
            tracker = t
            gate.reset()
            p.offset_m = road.distance_m  // the raw fix is that far from the route
            return MatchedProgress(progress: p, road: road, onRoute: true, offRouteOffset_m: 0)
        }
        guard let p = tracker.update(raw) else { return nil }
        let deviating = gate.record(offset_m: p.offset_m, road_m: road.distance_m, divergence_deg: MapMatcher.angle(p.bearing, road.bearing_deg))
        return MatchedProgress(progress: p, road: road, onRoute: false, offRouteOffset_m: deviating ? .infinity : p.offset_m)
    }
}

/// Hysteresis before the matcher alone reports a deviation (LB-106). Feed it each fix the matcher puts on another road
/// than the route; reset it on the route or with no road. A fix counts when it lies within `nearRoad_m` of that road
/// (a stray match, or an outlier that fits neither road, does not) and is more than `minOffset_m` off the route line or
/// that road diverges from the route by more than `minDivergence_deg`. A deviation starts after `fixes` counting fixes
/// in a row and lasts until reset, wherever the noise puts later fixes.
public struct DeviationGate {
    public var nearRoad_m = 10.0, minOffset_m = 15.0, minDivergence_deg = 30.0, fixes = 2
    public private(set) var streak = 0, deviating = false
    public init() {}
    /// True while deviating.
    public mutating func record(offset_m: Double, road_m: Double, divergence_deg: Double) -> Bool {
        let counts = road_m < nearRoad_m && (offset_m > minOffset_m || divergence_deg > minDivergence_deg)
        streak = counts ? streak + 1 : 0
        deviating = deviating || streak >= fixes
        return deviating
    }
    public mutating func reset() { streak = 0; deviating = false }
}
