import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// A stop down a dead end: north 5 vertices (111 m each) to the stop, then back along the same street.
final class StopUTurnTests: XCTestCase {
    static let lat0 = 35.0, lon = -78.9, step = 0.001

    func makeTracker() throws -> RouteTracker {
        let out = (0...5).map { [Self.lon, Self.lat0 + Double($0) * Self.step] }, coords = out + out.dropLast().reversed()
        func m(_ type: String, _ idx: Int) -> [String: Any] {
            ["type": type, "location": ["lat": coords[idx][1], "lon": Self.lon], "geometry_index": idx, "bearing_before_deg": 0, "bearing_after_deg": 0,
             "distance_m": 0, "duration_s": 10, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "",
             "instruction": type, "road": "", "distance_before_m": 0]
        }
        let json: [String: Any] = ["distance_m": 1112, "duration_s": 100, "geometry": ["type": "LineString", "coordinates": coords],
                                   "snapped_origin": ["lat": Self.lat0, "lon": Self.lon], "snapped_destination": ["lat": Self.lat0, "lon": Self.lon],
                                   "maneuvers": [m("depart", 0), m("arrive_waypoint", 5), m("depart", 5), m("arrive", 10)], "warnings": []]
        let route = try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: json))
        return RouteTracker(route: route, line: coords.map { GeoPoint(latitude: $0[1], longitude: $0[0]) })
    }

    func fix(_ north: Double, east_m: Double = 0) -> GeoPoint {
        GeoPoint(latitude: Self.lat0 + north * Self.step, longitude: Self.lon + east_m / (111_195 * cos(Self.lat0 * .pi / 180)))
    }

    /// Feeds fixes and returns the last progress.
    func drive(_ t: inout RouteTracker, _ norths: [Double]) throws -> GuidanceProgress {
        var last: GuidanceProgress?
        for n in norths { last = t.update(fix(n)) }
        return try XCTUnwrap(last)
    }

    func passed(_ t: RouteTracker, _ p: GuidanceProgress) -> Int { StopNumbering.passed(route: t.route, step: p.step) }

    func testStopIsNotSkippedOnTheWayIn() throws {
        var t = try makeTracker()
        for n in [1.0, 3, 4.4, 4.7] {  // 67 and 33 m short: the way back lies here too
            let p = try drive(&t, [n])
            XCTAssertEqual(p.step, 1, "at \(n)"); XCTAssertEqual(p.bearing, 0, accuracy: 0.1)
        }
        XCTAssertEqual(try drive(&t, [4.85]).stopArrival, 1)
        let back = try drive(&t, [4.97, 4.8, 4.4, 3])
        XCTAssertEqual(back.step, 3); XCTAssertEqual(passed(t, back), 1)
        XCTAssertEqual(back.bearing, 180, accuracy: 0.1); XCTAssertLessThan(back.offset_m, 1)
    }

    func testTurningRoundJustShortCountsTheStop() throws {
        var t = try makeTracker()
        _ = try drive(&t, [1, 3, 4.4, 4.85, 4.9])  // 11 m short
        let p = try drive(&t, [4.8])
        XCTAssertEqual(passed(t, p), 1); XCTAssertEqual(p.bearing, 180, accuracy: 0.1)  // on the way back at once: no reroute
    }

    func testTurningIntoACarParkShortCountsTheStop() throws {
        var t = try makeTracker()
        _ = try drive(&t, [1, 3, 4.4, 4.78])  // 24 m short
        let p = try XCTUnwrap(t.update(fix(4.78, east_m: 15)))
        XCTAssertEqual(passed(t, p), 1)
    }

    func testPassingOnARoadBesideTheStopDoesNotCountIt() throws {
        var t = try makeTracker()
        _ = try drive(&t, [1, 3, 4.4])
        var p: GuidanceProgress?
        for n in [4.78, 4.85, 4.9] { p = t.update(fix(n, east_m: 25)) }
        XCTAssertEqual(passed(t, try XCTUnwrap(p)), 0)
    }

    func testTurningRoundFarShortDoesNotCountTheStop() throws {
        var t = try makeTracker()
        let p = try drive(&t, [1, 3, 4.4, 4.55, 4.3, 4, 3])  // 50 m short
        XCTAssertEqual(p.step, 1); XCTAssertEqual(passed(t, p), 0)
    }

    func testDrivingOnPastTheStopReleasesIt() throws {
        var t = try makeTracker()
        _ = try drive(&t, [1, 3, 4.4])
        let p = try drive(&t, [5.3])  // past the end of the leg in
        XCTAssertEqual(passed(t, p), 1)
    }

    func testSeekPastAStopCountsIt() throws {
        var t = try RouteTrackerTests.helper().makeTracker(mid: "arrive_waypoint")
        t.seek(near: fix(8))
        let p = try XCTUnwrap(t.update(fix(8)))
        XCTAssertEqual(p.step, 2); XCTAssertEqual(passed(t, p), 1); XCTAssertLessThan(p.offset_m, 1)
    }
}

final class NearArrivalTests: XCTestCase {
    func latches(_ n: inout NearArrival, lastLeg: Bool = true, remaining: Double = 60, offset: Double = 25, pin: Double = 30, speed: Double = 2, accuracy: Double = 8) -> Bool {
        n.latches(lastLeg: lastLeg, remaining_m: remaining, offset_m: offset, pin_m: pin, speed_mps: speed, accuracy_m: accuracy)
    }

    func testTwoSlowFixesInTheCarParkLatch() {
        var n = NearArrival()
        XCTAssertFalse(latches(&n)); XCTAssertTrue(latches(&n))
    }

    func testDoesNotLatchOtherwise() {
        func never(_ f: (inout NearArrival) -> Bool, _ why: String) {
            var n = NearArrival()
            for _ in 0..<4 { XCTAssertFalse(f(&n), why) }
        }
        never({ self.latches(&$0, speed: 12) }, "driving past")
        never({ self.latches(&$0, speed: -1) }, "speed unknown")
        never({ self.latches(&$0, offset: 3) }, "still on the road")
        never({ self.latches(&$0, pin: 90) }, "not by the pin")
        never({ self.latches(&$0, remaining: 400) }, "far from the end")
        never({ self.latches(&$0, lastLeg: false) }, "a stop still ahead")
        never({ self.latches(&$0, accuracy: -1) }, "estimated position")
    }
}
