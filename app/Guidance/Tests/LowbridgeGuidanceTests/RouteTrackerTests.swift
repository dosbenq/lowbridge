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

    // LB-081: movement gate

    /// A parked phone at the route start: fixes wander up to ~70 m (accuracy 20 to 65 m), speed 0 or unknown.
    func testParkedDriftNeverReroutes() throws {
        var t = try makeTracker(), d = OffRouteDetector()
        let wander: [(Double, Double, Double)] = [(0, 0, 20), (-40, 30, 30), (-55, 45, 50), (-60, -30, 65), (-70, 10, 65),
                                                   (-65, 30, 65), (-45, -50, 40), (-68, 20, 65), (-62, -35, 50), (0, 5, 20)]
        var offs = 0, n = 0
        for round in 0..<6 {
            for (i, w) in wander.enumerated() {
                let f = fix(0, east_m: w.1), g = GeoPoint(latitude: f.latitude + w.0 / 111_195, longitude: f.longitude)
                let p = try XCTUnwrap(t.update(g))
                if p.offset_m > 40 { offs += 1 }
                n += 1
                let speed: Double = (round + i) % 2 == 0 ? 0 : -1
                XCTAssertFalse(d.record(offset_m: p.offset_m, at: g, speed_mps: speed, accuracy_m: w.2), "fix \(n)")
            }
        }
        XCTAssertGreaterThan(offs, 10)  // the drift really does leave the 40 m corridor
    }

    func testWrongTurnAtLowSpeedStillReroutes() throws {
        var t = try makeTracker(), d = OffRouteDetector()
        let on = fix(0.2), p0 = try XCTUnwrap(t.update(on))
        XCTAssertFalse(d.record(offset_m: p0.offset_m, at: on, speed_mps: 4, accuracy_m: 5))
        let a = fix(0.3, east_m: 50), b = fix(0.3, east_m: 54)  // turned into a side street, 4 m/s
        XCTAssertFalse(d.record(offset_m: try XCTUnwrap(t.update(a)).offset_m, at: a, speed_mps: 4, accuracy_m: 5))
        XCTAssertTrue(d.record(offset_m: try XCTUnwrap(t.update(b)).offset_m, at: b, speed_mps: 4, accuracy_m: 5))  // as soon as before
    }

    func testUnknownSpeedNeedsDisplacementBeyondAccuracy() throws {
        var d = OffRouteDetector()
        let home = fix(0)
        XCTAssertFalse(d.record(offset_m: 3, at: home, speed_mps: -1, accuracy_m: 10))
        XCTAssertFalse(d.record(offset_m: 60, at: fix(0, east_m: 60), speed_mps: -1, accuracy_m: 10))
        XCTAssertFalse(d.record(offset_m: 90, at: fix(0, east_m: 90), speed_mps: -1, accuracy_m: 10))  // under 100 m away
        XCTAssertFalse(d.record(offset_m: 130, at: fix(0, east_m: 130), speed_mps: -1, accuracy_m: 80))  // under 2x accuracy
        XCTAssertFalse(d.record(offset_m: 130, at: fix(0, east_m: 130), speed_mps: -1, accuracy_m: 10))  // first counting fix
        XCTAssertTrue(d.record(offset_m: 140, at: fix(0, east_m: 140), speed_mps: -1, accuracy_m: 10))
    }

    func testStartingFarFromTheRoadStillReroutes() {
        var d = OffRouteDetector()  // never on the route, parked or not: not gated
        XCTAssertFalse(d.record(offset_m: 300, at: fix(0, east_m: 300), speed_mps: 0, accuracy_m: 10))
        XCTAssertTrue(d.record(offset_m: 300, at: fix(0, east_m: 300), speed_mps: 0, accuracy_m: 10))
        d.reset(anchor: fix(0, east_m: 300))  // after that reroute, standing still there does not loop
        for _ in 0..<5 { XCTAssertFalse(d.record(offset_m: 300, at: fix(0, east_m: 330), speed_mps: 0.2, accuracy_m: 10)) }
        XCTAssertFalse(d.record(offset_m: 300, at: fix(0, east_m: 330), speed_mps: 8, accuracy_m: 10))
        XCTAssertTrue(d.record(offset_m: 300, at: fix(0, east_m: 340), speed_mps: 8, accuracy_m: 10))
    }

    /// NAV-6: out 5 vertices and back along the same street (a U-turn at vertex 5): after the turn the car is on the way back, never on the way out again.
    func testUTurnOnTheSameStreetDoesNotStepBack() throws {
        let out = (0...5).map { [Self.lon, Self.lat0 + Double($0) * Self.step] }, coords = out + out.dropLast().reversed()
        func m(_ type: String, _ idx: Int) -> [String: Any] {
            ["type": type, "location": ["lat": coords[idx][1], "lon": Self.lon], "geometry_index": idx, "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": 0, "duration_s": 10,
             "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "", "instruction": type, "road": "", "distance_before_m": 0]
        }
        let json: [String: Any] = ["distance_m": 1112, "duration_s": 100, "geometry": ["type": "LineString", "coordinates": coords],
                                   "snapped_origin": ["lat": Self.lat0, "lon": Self.lon], "snapped_destination": ["lat": Self.lat0, "lon": Self.lon],
                                   "maneuvers": [m("depart", 0), m("u_turn", 5), m("arrive", 10)], "warnings": []]
        let route = try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: json))
        var t = RouteTracker(route: route, line: coords.map { GeoPoint(latitude: $0[1], longitude: $0[0]) })
        var steps: [Int] = []
        for north in [1.0, 3, 4.9, 4.95, 5, 4.95, 4.6, 4.0, 3, 1] { steps.append(try XCTUnwrap(t.update(fix(north, east_m: 2))).step) }
        XCTAssertEqual(steps, steps.sorted(), "\(steps)")
        XCTAssertEqual(steps.last, 2)
    }

    /// A new route that goes on a little and then turns back along the same street (a reroute while driving away from the
    /// destination): until the U-turn the car is on the way out, not on the way back that runs through the same spot.
    private func outAndBack() throws -> RouteTracker {
        let turn = Self.lat0 + 0.4 * Self.step  // about 44 m up the street
        let coords = [[Self.lon, Self.lat0], [Self.lon, turn], [Self.lon, Self.lat0], [Self.lon, Self.lat0 - 2 * Self.step]]
        func m(_ type: String, _ idx: Int) -> [String: Any] {
            ["type": type, "location": ["lat": coords[idx][1], "lon": Self.lon], "geometry_index": idx, "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": 0, "duration_s": 10,
             "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "", "instruction": type, "road": "", "distance_before_m": 0]
        }
        let json: [String: Any] = ["distance_m": 311, "duration_s": 30, "geometry": ["type": "LineString", "coordinates": coords],
                                   "snapped_origin": ["lat": Self.lat0, "lon": Self.lon], "snapped_destination": ["lat": coords[3][1], "lon": Self.lon],
                                   "maneuvers": [m("depart", 0), m("u_turn", 1), m("arrive", 3)], "warnings": []]
        let route = try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: json))
        return RouteTracker(route: route, line: coords.map { GeoPoint(latitude: $0[1], longitude: $0[0]) })
    }

    func testDrivingToAUTurnStaysOnTheWayOut() throws {
        var t = try outAndBack()
        for north in [0.0, 0.05, 0.15, 0.25, 0.35] {
            let p = try XCTUnwrap(t.update(fix(north), course_deg: 0))
            XCTAssertEqual(p.snappedPoint.latitude, fix(north).latitude, accuracy: 1e-6)
            XCTAssertEqual(p.bearing, 0, accuracy: 1)
            XCTAssertEqual(p.step, 1)
        }
        let back = try XCTUnwrap(t.update(fix(0.3), course_deg: 180))  // after the turn
        XCTAssertEqual(back.bearing, 180, accuracy: 1)
        XCTAssertEqual(back.step, 2)
    }

    func testStandingAtTheStartOfARouteWithAUTurnDoesNotSkipToTheWayBack() throws {
        var t = try outAndBack()
        for _ in 0..<3 {
            let p = try XCTUnwrap(t.update(fix(0.05)))  // no course: not moving
            XCTAssertEqual(p.bearing, 0, accuracy: 1)
            XCTAssertEqual(p.step, 1)
        }
    }
}
