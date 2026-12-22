import CoreLocation
import Foundation
import LowbridgeEngine

/// The fix-intake rules `RouteModel` applies to every location update (NAV-16: split out of Routing.swift, no behaviour change).
/// Where fixes come from (the map's manager, and `NavBackground`'s while guidance runs) is `NavBackground`'s business;
/// this is what the model does with each one.
struct LocationService {
    /// A move under this (degrees, lat + lon summed) is not published: a stream of updates must not redraw SwiftUI.
    static let notableMove = 0.00005

    static func isNotableMove(from h: CLLocationCoordinate2D, to c: CLLocationCoordinate2D) -> Bool {
        abs(h.latitude - c.latitude) + abs(h.longitude - c.longitude) >= notableMove
    }

    private var lastFix: (c: CLLocationCoordinate2D, t: Double)?  // the speed when CoreLocation has none

    /// GPS speed from two fixes, for a fix CoreLocation gave none (-1).
    mutating func derivedSpeed(_ loc: CLLocation, now: Double) -> Double? {
        defer { lastFix = (loc.coordinate, now) }
        guard let l = lastFix, now - l.t > 0.2, now - l.t < 10 else { return nil }
        return MapMatcher.meters(l.c.latitude, l.c.longitude, loc.coordinate.latitude, loc.coordinate.longitude) / (now - l.t)
    }
}
