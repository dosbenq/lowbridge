import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-049 without a matcher (no graph loaded): `MatchedRouteTracker` is `RouteTracker` on the raw fix. With a matcher
/// it is covered on the NC graph by `MatchDrivesTests`.
final class MatchedTrackerTests: XCTestCase {
    func testWithoutMatcherFallsBackToRawSnap() throws {
        let base = try RouteTrackerTests.helper().makeTracker()
        var raw = base, matched = MatchedRouteTracker(route: base.route, line: base.line, matcher: nil)
        for (k, east) in [(1.0, 0.0), (2.5, 15), (3, 55)] {
            let g = RouteTrackerTests.helper().fix(k, east_m: east)
            let m = try XCTUnwrap(matched.update(GPSFix(lat: g.latitude, lon: g.longitude, time_s: k)))
            var expected = raw.update(g)
            if east > 25 { expected?.awayPoint = g }  // off the line: the car is shown where it is
            XCTAssertEqual(m.progress, expected)
            XCTAssertNil(m.onRoute)
            XCTAssertEqual(m.offRouteOffset_m, m.progress.offset_m)
        }
    }

    // LB-106: hysteresis before the matcher alone reports a deviation. (offset off the route line, distance to the
    // matched road, divergence of that road from the route)
    typealias Fix = (off: Double, road: Double, deg: Double)
    func gate(_ fixes: [Fix]) -> [Bool] {
        var g = DeviationGate()
        return fixes.map { g.record(offset_m: $0.off, road_m: $0.road, divergence_deg: $0.deg) }
    }

    func testOneQualifyingFixIsNotADeviation() {
        XCTAssertEqual(gate([(20, 2, 5)]), [false])
        XCTAssertEqual(gate([(20, 2, 5), (3, 2, 5)]), [false, false])  // the second is back near the route line
    }

    func testTwoQualifyingFixesInARowStartOne() {
        XCTAssertEqual(gate([(20, 2, 5), (22, 3, 5)]), [false, true])           // far off the line
        XCTAssertEqual(gate([(6, 2, 90), (8, 3, 85)]), [false, true])           // turning off: road diverges, close to the line
        XCTAssertEqual(gate([(20, 2, 5), (6, 2, 90)]), [false, true])           // either reason, fix by fix
        XCTAssertEqual(gate([(20, 2, 5), (3, 2, 5), (20, 2, 5)]), [false, false, false])  // not in a row
    }

    func testStrictThresholds() {
        XCTAssertEqual(gate([(15, 2, 30), (15, 2, 30)]), [false, false])        // 15 m and 30 degrees are not enough
        XCTAssertEqual(gate([(15.1, 2, 0), (0, 2, 30.1)]), [false, true])
        XCTAssertEqual(gate([(20, 10, 90), (20, 10, 90)]), [false, false])      // 10 m or more from that road: a stray match
        XCTAssertEqual(gate([(20, 9.9, 90), (20, 9.9, 90)]), [false, true])
    }

    func testDeviationLastsUntilReset() {
        var g = DeviationGate()
        for f in [(20.0, 2.0, 5.0), (20, 2, 5)] { _ = g.record(offset_m: f.0, road_m: f.1, divergence_deg: f.2) }
        XCTAssertTrue(g.record(offset_m: 2, road_m: 30, divergence_deg: 0))  // noise near the route, still on the other road
        g.reset()  // back on the route
        XCTAssertFalse(g.deviating)
        XCTAssertFalse(g.record(offset_m: 20, road_m: 2, divergence_deg: 5))
    }

    /// With `OffRouteDetector` (two fixes), the matcher alone reroutes on the third fix on another road: two to open
    /// the gate, and one more that still matches another road.
    func testRerouteNeedsAThirdFixOnTheOtherRoad() {
        func reroutes(_ fixes: [Fix]) -> [Bool] {
            var g = DeviationGate(), d = OffRouteDetector()
            return fixes.map { d.record(offset_m: g.record(offset_m: $0.off, road_m: $0.road, divergence_deg: $0.deg) ? .infinity : $0.off) }
        }
        XCTAssertEqual(reroutes([(20, 2, 5), (21, 3, 5), (19, 4, 5)]), [false, false, true])
        XCTAssertEqual(reroutes([(20, 2, 5), (21, 3, 5), (4, 30, 5)]), [false, false, true])  // latched
        // The LB-049 rule (one fix, 10 m, no angle) rerouted on the second.
        var g = DeviationGate(), d = OffRouteDetector()
        g.fixes = 1; g.minOffset_m = 10; g.minDivergence_deg = 180
        XCTAssertEqual([(11.0, 3.0, 11.0), (6.4, 7, 13)].map { d.record(offset_m: g.record(offset_m: $0.0, road_m: $0.1, divergence_deg: $0.2) ? .infinity : $0.0) },
                       [false, true])
    }
}
