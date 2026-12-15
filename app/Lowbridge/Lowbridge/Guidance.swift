import CoreLocation
import LowbridgeEngine
@_exported import LowbridgeGuidance

// Route snapping, progress, next-maneuver selection and off-route detection live in app/Guidance (LowbridgeGuidance,
// tested in CI). This file only adapts CoreLocation types to the package's plain lat/lon ones, so callers are unchanged.

extension GeoPoint {
    init(_ c: CLLocationCoordinate2D) { self.init(latitude: c.latitude, longitude: c.longitude) }
}

extension GuidanceProgress {
    var snapped: CLLocationCoordinate2D { .init(latitude: snappedPoint.latitude, longitude: snappedPoint.longitude) }
}

extension RouteTracker {
    init(route: Route, line: [CLLocationCoordinate2D], stopOffset: Int = 0) { self.init(route: route, line: line.map(GeoPoint.init), stopOffset: stopOffset) }
    mutating func update(_ fix: CLLocationCoordinate2D) -> GuidanceProgress? { update(GeoPoint(fix)) }
}
