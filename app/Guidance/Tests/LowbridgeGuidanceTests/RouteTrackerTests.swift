import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// A straight route north from (35, -78.9): 11 vertices 111 m apart, depart at 0, a right turn at 5, arrive at 10.
final class RouteTrackerTests: XCTestCase {
    static let lat0 = 35.0, lon = -78.9, step = 0.001  // 0.001 deg of latitude = 111.2 m

    func makeTracker(mid: String = "turn") throws -> RouteTracker {
        let coords = (0...10).map { [Self.lon, Self.lat0 + Double($0) * Self.step] }
        func m(_ type: String, _ idx: Int, _ dur: Double) -> [String: Any] {
            ["type": type, "location": ["lat": coords[idx][1], "lon": Self.lon], "geometry_index": idx,
             "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": 0, "duration_s": dur,
             "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "",
             "instruction": type, "road": "", "distance_before_m": 0]
        }
        let json: [String: Any] = [
            "distance_m": 1112, "duration_s": 100, "geometry": ["type": "LineString", "coordinates": coords],
            "snapped_origin": ["lat": Self.lat0, "lon": Self.lon], "snapped_destination": ["lat": Self.lat0 + 0.01, "lon": Self.lon],
            "maneuvers": [m("depart", 0, 50), m(mid, 5, 50), m("arrive", 10, 0)], "warnings": [],
        ]
        let route = try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: json))
        return RouteTracker(route: route, line: coords.map { GeoPoint(latitude: $0[1], longitude: $0[0]) })
    }

    func fix(_ north: Double, east_m: Double = 0) -> GeoPoint {
        GeoPoint(latitude: Self.lat0 + north * Self.step, longitude: Self.lon + east_m / (111_195 * cos(Self.lat0 * .pi / 180)))
    }

    func testSnapsOntoLine() throws {
        var t = try makeTracker()
        let p = try XCTUnwrap(t.update(fix(2.5, east_m: 15)))
        XCTAssertEqual(p.offset_m, 15, accuracy: 0.5)
        XCTAssertEqual(p.snappedPoint.longitude, Self.lon, accuracy: 1e-9)
        XCTAssertEqual(p.snappedPoint.latitude, Self.lat0 + 2.5 * Self.step, accuracy: 1e-7)
        XCTAssertEqual(p.bearing, 0, accuracy: 0.01)
    }

    func testProgressAndManeuverAdvance() throws {
        var t = try makeTracker()
        let start = try XCTUnwrap(t.update(fix(0.1)))
        XCTAssertEqual(start.step, 1)  // the turn at vertex 5 is upcoming
        XCTAssertEqual(start.toStep_m, 5 * 111.195 - 11.1, accuracy: 1)
        XCTAssertEqual(start.remaining_m, 10 * 111.195 - 11.1, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(t.update(fix(4.9))).step, 1)
        let past = try XCTUnwrap(t.update(fix(5.2)))
        XCTAssertEqual(past.step, 2)  // passed the turn: arrive is next
        XCTAssertEqual(past.toStep_m, 4.8 * 111.195, accuracy: 1)
        XCTAssertFalse(past.arrived)
        let end = try XCTUnwrap(t.update(fix(10)))
        XCTAssertEqual(end.step, 2)
        XCTAssertTrue(end.arrived)
    }

    func testStopArrival() throws {  // LB-051: the vertex 5 maneuver is a stop
        var t = try makeTracker(mid: "arrive_waypoint")
        XCTAssertNil(try XCTUnwrap(t.update(fix(2))).stopArrival)
        XCTAssertEqual(try XCTUnwrap(t.update(fix(4.9))).stopArrival, 1)  // 11 m short of the stop
        XCTAssertNil(try XCTUnwrap(t.update(fix(5.2))).stopArrival)       // on to the destination
        var plain = try makeTracker()
        XCTAssertNil(try XCTUnwrap(plain.update(fix(4.9))).stopArrival)
    }

    func testTimeScalesWithDistanceLeft() throws {
        var t = try makeTracker()
        let p = try XCTUnwrap(t.update(fix(2.5)))  // half way to the turn: 25 s of the first step, 50 s of the second
        XCTAssertEqual(p.toStep_s, 25, accuracy: 0.5)
        XCTAssertEqual(p.remaining_s, 75, accuracy: 0.5)
    }

    func testSnapOnlySearchesForwardWindow() throws {
        // A fix beside a vertex far ahead (more than 600 m) must not pull the snap there.
        var t = try makeTracker()
        let p = try XCTUnwrap(t.update(fix(9)))
        XCTAssertLessThan(p.snappedPoint.latitude, Self.lat0 + 6.5 * Self.step)
        XCTAssertGreaterThan(p.offset_m, 300)
    }

    func testOffRouteTriggersOnTwoFarFixes() {
        var d = OffRouteDetector()
        XCTAssertFalse(d.record(offset_m: 41))  // one fix is not enough
        XCTAssertTrue(d.record(offset_m: 60))
        d.reset()
        XCTAssertFalse(d.record(offset_m: 100))
    }

    func testOffRouteThresholdAndRecovery() {
        var d = OffRouteDetector()
        XCTAssertFalse(d.record(offset_m: 40))  // exactly 40 m is still on route
        XCTAssertFalse(d.record(offset_m: 40))
        XCTAssertFalse(d.record(offset_m: 90))
        XCTAssertFalse(d.record(offset_m: 5))   // back on the line resets the count
        XCTAssertFalse(d.record(offset_m: 90))
        XCTAssertTrue(d.record(offset_m: 90))
    }

    func testOffRouteFromTracker() throws {
        var t = try makeTracker(), d = OffRouteDetector()
        let a = try XCTUnwrap(t.update(fix(3, east_m: 55))), b = try XCTUnwrap(t.update(fix(3.1, east_m: 55)))
        XCTAssertFalse(d.record(offset_m: a.offset_m))
        XCTAssertTrue(d.record(offset_m: b.offset_m))
    }
}
