import CoreLocation
import LowbridgeEngine
@_exported import LowbridgeGuidance

// Route snapping, progress, next-maneuver selection and off-route detection live in app/Guidance (LowbridgeGuidance,
// tested in CI). This file only adapts CoreLocation types to the package's plain lat/lon ones, so callers are unchanged.

extension GeoPoint {
    init(_ c: CLLocationCoordinate2D) { self.init(latitude: c.latitude, longitude: c.longitude) }
}

extension GuidanceProgress {
    /// Where the map draws the car: on the route while it is on it, else where it is.
    var shown: CLLocationCoordinate2D { .init(latitude: shownPoint.latitude, longitude: shownPoint.longitude) }
}

extension RouteTracker {
    init(route: Route, line: [CLLocationCoordinate2D]) { self.init(route: route, line: line.map(GeoPoint.init)) }
    mutating func update(_ fix: CLLocationCoordinate2D) -> GuidanceProgress? { update(GeoPoint(fix)) }
}

extension MatchedRouteTracker {  // LB-049: guidance on the map-matched road
    init(route: Route, line: [CLLocationCoordinate2D], matcher: MapMatcher?) { self.init(route: route, line: line.map(GeoPoint.init), matcher: matcher) }
}

extension GPSFix {
    /// Course and speed are negative when CoreLocation does not know them; the matcher then ignores them.
    init(_ l: CLLocation) {
        self.init(lat: l.coordinate.latitude, lon: l.coordinate.longitude, course_deg: l.course, speed_mps: l.speed,
                  time_s: l.timestamp.timeIntervalSinceReferenceDate)
    }
}
