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
    /// A deviation starts with a fix matched to another road that lies within this of that road and more than this off
    /// the route line (a stray match, or an outlier that fits neither road, is not one); it lasts while fixes match
    /// other roads, wherever the noise puts them.
    public var minOffset_m = 10.0
    private var deviating = false

    public init(route: Route, line: [GeoPoint], matcher: MapMatcher?, stopOffset: Int = 0) {
        tracker = RouteTracker(route: route, line: line, stopOffset: stopOffset)
        self.matcher = matcher
    }

    public mutating func update(_ fix: GPSFix) -> MatchedProgress? {
        let raw = GeoPoint(latitude: fix.lat, longitude: fix.lon)
        guard let road = matcher?.update(fix) else {
            deviating = false
            return tracker.update(raw).map { MatchedProgress(progress: $0, offRouteOffset_m: $0.offset_m) }
        }
        var t = tracker
        if var p = t.update(GeoPoint(latitude: road.lat, longitude: road.lon)), p.offset_m <= tolerance_m,
           MapMatcher.angle(p.bearing, road.bearing_deg) <= tolerance_deg {
            tracker = t
            deviating = false
            p.offset_m = road.distance_m  // the raw fix is that far from the route
            return MatchedProgress(progress: p, road: road, onRoute: true, offRouteOffset_m: 0)
        }
        guard let p = tracker.update(raw) else { return nil }
        deviating = deviating || (p.offset_m > minOffset_m && road.distance_m < minOffset_m)
        return MatchedProgress(progress: p, road: road, onRoute: false, offRouteOffset_m: deviating ? .infinity : p.offset_m)
    }
}
