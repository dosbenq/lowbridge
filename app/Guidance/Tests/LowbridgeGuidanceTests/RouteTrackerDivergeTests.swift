import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-076: where an exit ramp leaves the mainline, the tracker must stay on the mainline until the car is clearly past
/// the split. Fixtures: the US-70 exit to Downtown on the chapelhill-greensboro route (the ramp curves back over the road).
final class RouteTrackerDivergeTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    func load() throws -> (Route, [GeoPoint], [Double], Int) {
        let route = try JSONDecoder().decode(Route.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("chapelhill-greensboro.route.json")))
        let line = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        var along = [0.0]
        for i in line.indices.dropFirst() { along.append(along[i - 1] + RouteTracker.meters(line[i - 1], line[i])) }
        let gore = route.maneuvers.first { $0.type == "off_ramp" && $0.geometry_index > 1500 }!.geometry_index
        return (route, line, along, gore)
    }

    func point(_ line: [GeoPoint], _ along: [Double], at s: Double, lateral: Double) -> GeoPoint {
        let i = min(max((along.firstIndex { $0 > s } ?? along.count - 1) - 1, 0), line.count - 2)
        let (a, b) = (line[i], line[i + 1]), t = (s - along[i]) / max(along[i + 1] - along[i], 1e-9)
        let lat = a.latitude + t * (b.latitude - a.latitude), lon = a.longitude + t * (b.longitude - a.longitude)
        let br = RouteTracker.bearing(a, b) * .pi / 180, k = cos(lat * .pi / 180) * 111_195
        return GeoPoint(latitude: lat - lateral * sin(br) / 111_195, longitude: lon + lateral * cos(br) / k)
    }

    /// Fixes at 1 Hz, 25 to 32 m/s, 0 to 9 m either side of the lane centre line: every fix of the approach to the gore
    /// must snap within a few metres of where the car is, not onto the ramp.
    func testApproachToExitStaysOnMainline() throws {
        let (route, line, along, gore) = try load()
        let g = along[gore]
        var bad: [String] = []
        for speed in [25.0, 28.0, 32.0] {
            for lateral in stride(from: -9.0, through: 9.0, by: 1.5) {
                var t = RouteTracker(route: route, line: line), x = 0.0  // follow the route in from the start, as the app does
                while x < g - 600 { _ = t.update(point(line, along, at: x, lateral: 0)); x += 100 }
                x = g - 600
                while x < g + 20 {
                    let fix = point(line, along, at: x, lateral: lateral)
                    let p = t.update(fix)!
                    if p.offset_m > 15 || RouteTracker.meters(p.snappedPoint, point(line, along, at: min(x, g), lateral: 0)) > 15 && x < g - 5 {
                        bad.append("speed \(speed) lateral \(lateral) at \(Int(x - g)) m: offset \(Int(p.offset_m))")
                    }
                    x += speed
                }
            }
        }
        XCTAssertTrue(bad.isEmpty, bad.prefix(5).joined(separator: "; "))
    }
}
