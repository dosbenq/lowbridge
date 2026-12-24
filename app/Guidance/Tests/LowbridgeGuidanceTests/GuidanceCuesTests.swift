import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

private func man(_ type: String, _ text: String, dist: Double) -> Maneuver {
    let j: [String: Any] = ["type": type, "location": ["lat": 0, "lon": 0], "geometry_index": 0, "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": dist,
                            "duration_s": 0, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "", "instruction": text, "road": "", "distance_before_m": 0]
    return try! JSONDecoder().decode(Maneuver.self, from: JSONSerialization.data(withJSONObject: j))
}

private func feature(_ type: String, _ at: Double) -> RoadFeature {
    let j: [String: Any] = ["type": type, "distance_m": at, "length_m": 0, "location": ["lat": 0, "lon": 0], "applies_to": "all", "detail": "", "osm_way_id": 1]
    return try! JSONDecoder().decode(RoadFeature.self, from: JSONSerialization.data(withJSONObject: j))
}

final class JunctionCueTests: XCTestCase {
    /// The turn is 1000 m along the route.
    private func say(_ features: [RoadFeature]?, type: String = "turn", text: String = "Turn left onto Main Street", d: Double = 100) -> String {
        JunctionCue.phrase(text, maneuvers: [man("depart", "Head north", dist: 1000), man(type, text, dist: 500), man("arrive", "You have arrived", dist: 0)],
                           step: 1, features: features, toStep_m: d)
    }
    private let plain = "Turn left onto Main Street"

    func testSignalAtTheTurn() {
        XCTAssertEqual(say([feature("traffic_signals", 1000)]), "At the light, turn left onto Main Street")
        XCTAssertEqual(say([feature("traffic_signals", 972)]), "At the light, turn left onto Main Street")  // stop line before the junction
        XCTAssertEqual(say([feature("traffic_signals", 1022)]), "At the light, turn left onto Main Street")  // second carriageway
    }

    func testStopSignAtTheTurn() {
        XCTAssertEqual(say([feature("stop", 990)], text: "Turn right"), "At the stop sign, turn right")
        XCTAssertEqual(say([feature("stop", 1000)], text: "Turn right"), "At the stop sign, turn right")
    }

    func testFullSentenceWithDistance() {
        let t = say([feature("traffic_signals", 1000)], d: 240)
        XCTAssertEqual(VoicePrompt.text(instruction: t, type: "turn", threshold: 250, last: false, d: 240), "In 800 feet, at the light, turn left onto Main Street")
    }

    func testEndOfRoadGivesWayToTheLight() {
        XCTAssertEqual(say([feature("traffic_signals", 1000)], text: "At the end of the road, turn left onto Main Street"),
                       "At the light, turn left onto Main Street")
    }

    func testNothingMappedNothingSaid() {
        XCTAssertEqual(say(nil), plain)
        XCTAssertEqual(say([]), plain)
        XCTAssertEqual(say([feature("give_way", 1000), feature("level_crossing", 1000)]), plain)
    }

    func testOutsideTheWindow() {
        XCTAssertEqual(say([feature("traffic_signals", 960)]), plain)
        XCTAssertEqual(say([feature("traffic_signals", 1035)]), plain)
        XCTAssertEqual(say([feature("stop", 1015)]), plain)  // past the turn: not this approach's sign
        XCTAssertEqual(say([feature("stop", 960)]), plain)
    }

    func testBothSignalAndStopSaysNeither() {
        XCTAssertEqual(say([feature("stop", 995), feature("traffic_signals", 1000)]), plain)
    }

    func testOnlyNear() {
        let f = [feature("traffic_signals", 1000)]
        XCTAssertEqual(say(f, d: 800), plain)
        XCTAssertEqual(say(f, d: 301), plain)
        XCTAssertNotEqual(say(f, d: 300), plain)
    }

    /// An earlier light the car has not reached yet: "at the light" would send the driver left there.
    func testAnotherLightFirstSaysNothingUntilPassed() {
        let f = [feature("traffic_signals", 880), feature("traffic_signals", 1000)]
        XCTAssertEqual(say(f, d: 240), plain)
        XCTAssertEqual(say(f, d: 125), plain)
        XCTAssertEqual(say(f, d: 60), "At the light, turn left onto Main Street")
    }

    func testAnotherStopSignFirst() {
        XCTAssertEqual(say([feature("stop", 900), feature("stop", 998)], d: 200), plain)
        XCTAssertEqual(say([feature("stop", 900), feature("stop", 998)], d: 50), "At the stop sign, turn left onto Main Street")
    }

    func testTwoNodesOfOneJunctionAreOneLight() {
        XCTAssertEqual(say([feature("traffic_signals", 965), feature("traffic_signals", 995)], d: 200), "At the light, turn left onto Main Street")
    }

    /// A keep 12 m after a turn at a light: the light is the turn's, and behind the car by then.
    func testLightOfThePreviousTurnIsNotRepeated() {
        let ms = [man("depart", "Head north", dist: 500), man("turn", "Turn right", dist: 12), man("keep", "Keep left", dist: 300), man("arrive", "You have arrived", dist: 0)]
        let f = [feature("traffic_signals", 500)]
        XCTAssertEqual(JunctionCue.phrase("Turn right", maneuvers: ms, step: 1, features: f, toStep_m: 50), "At the light, turn right")
        XCTAssertEqual(JunctionCue.phrase("Keep left", maneuvers: ms, step: 2, features: f, toStep_m: 11), "Keep left")
    }

    func testOnlyRealTurns() {
        let f = [feature("traffic_signals", 1000)]
        for type in ["turn", "keep", "fork"] { XCTAssertNotEqual(say(f, type: type), plain) }
        for type in ["arrive", "arrive_waypoint", "depart", "merge", "off_ramp", "roundabout", "continue", "u_turn"] { XCTAssertEqual(say(f, type: type), plain) }
        XCTAssertEqual(say(f, type: "on_ramp", text: "Turn left onto the ramp for I-40"), "At the light, turn left onto the ramp for I-40")
        XCTAssertEqual(say(f, type: "on_ramp", text: "Take the ramp for I-40"), "Take the ramp for I-40")
    }

    func testNeverSaysSafeOrCounts() {
        for c in [JunctionCue.Control.light, .stopSign] {
            for w in ["safe", "clear", "next", "after", "go"] { XCTAssertFalse(c.phrase.lowercased().split(separator: " ").contains(Substring(w))) }
        }
    }
}

final class ArrivalAheadCueTests: XCTestCase {
    private let here = GeoPoint(latitude: 35.99, longitude: -78.90)
    private let far = GeoPoint(latitude: 35.995, longitude: -78.90)  // about 550 m north

    private func say(_ c: inout ArrivalAheadCue, route: Int = 1, side: StreetSide? = .right, d: Double = 400, leg: Double = 1200, legSpeed: Double = 8,
                     v: Double = 9, at: GeoPoint? = nil, busy: Bool = false, muted: Bool = false, alertsOnly: Bool = false, metric: Bool = false) -> SpokenPrompt? {
        c.update(route: route, side: side, toStep_m: d, legLength_m: leg, legSpeed: legSpeed, speed_mps: v, at: at ?? here, busy: busy,
                 muted: muted, alertsOnly: alertsOnly, metric: metric)
    }

    func testQuarterMileOncePerRoute() {
        var c = ArrivalAheadCue()
        XCTAssertNil(say(&c, d: 500))
        XCTAssertEqual(say(&c, d: 405), SpokenPrompt(text: "In a quarter mile, your destination will be on the right", audible: true))
        XCTAssertNil(say(&c, d: 390))
        XCTAssertNil(say(&c, d: 200, at: far))
    }

    func testLeftFeetAndMetric() {
        var c = ArrivalAheadCue()
        XCTAssertEqual(say(&c, side: .left, d: 250, leg: 600)?.text, "In 800 feet, your destination will be on the left")
        var m = ArrivalAheadCue()
        XCTAssertEqual(say(&m, d: 405, metric: true)?.text, "In 400 meters, your destination will be on the right")
    }

    func testUnknownSideSaysNothing() {
        var c = ArrivalAheadCue()
        XCTAssertNil(say(&c, side: nil))
        XCTAssertNotNil(say(&c))  // and does not use up the route
    }

    func testWaitsWhileBusy() {
        var c = ArrivalAheadCue()
        XCTAssertNil(say(&c, d: 410, busy: true))
        XCTAssertNotNil(say(&c, d: 380))
    }

    /// Just after the previous turn: its words come first.
    func testNotRightAfterThePreviousTurn() {
        var c = ArrivalAheadCue()
        XCTAssertNil(say(&c, d: 390, leg: 400, v: 9))  // 10 m into the leg
        XCTAssertNotNil(say(&c, d: 350, leg: 400, v: 9))
    }

    /// Never just before "You have arrived".
    func testLeavesRoomBeforeTheArrivalPrompt() {
        var c = ArrivalAheadCue()
        XCTAssertNil(say(&c, d: 140))  // too near
        XCTAssertNil(say(&c, d: 240, legSpeed: 25, v: 27))  // fast road: the arrival prompt is at 110 m, under 5 s away
        XCTAssertNotNil(say(&c, d: 410, legSpeed: 25, v: 27))
    }

    func testParkedSaysNothing() {
        var c = ArrivalAheadCue()
        XCTAssertNil(say(&c, v: 0))
        XCTAssertNil(say(&c, v: -1))
    }

    func testRerouteLoopSaysItOnce() {
        var c = ArrivalAheadCue()
        XCTAssertNotNil(say(&c, route: 1))
        XCTAssertNil(say(&c, route: 2))
        XCTAssertNil(say(&c, route: 3))
        XCTAssertNotNil(say(&c, route: 4, at: far))  // drove on: a new route may say it
        c.reset()
        XCTAssertNotNil(say(&c, route: 4, at: far))
    }

    func testMuteAndAlertsOnlyConsume() {
        var c = ArrivalAheadCue()
        XCTAssertEqual(say(&c, muted: true)?.audible, false)
        XCTAssertNil(say(&c))
        var a = ArrivalAheadCue()
        XCTAssertEqual(say(&a, alertsOnly: true)?.audible, false)
    }
}

final class RerouteCueTests: XCTestCase {
    private let start = GeoPoint(latitude: 35.9940, longitude: -78.8986)
    private let near = GeoPoint(latitude: 35.9946, longitude: -78.8986)  // about 67 m
    private let far = GeoPoint(latitude: 35.9960, longitude: -78.8986)   // about 220 m

    private func off(_ c: inout RerouteCue, _ route: Int, _ at: GeoPoint, _ now: Double, muted: Bool = false, alertsOnly: Bool = false) -> SpokenPrompt? {
        c.offRoute(route: route, at: at, now: now, muted: muted, alertsOnly: alertsOnly)
    }

    func testOncePerRouteHoweverManyFixes() {
        var c = RerouteCue()
        XCTAssertEqual(off(&c, 1, start, 0), SpokenPrompt(text: "Rerouting", audible: true))
        XCTAssertNil(off(&c, 1, start, 1))
        XCTAssertNil(off(&c, 1, far, 60))  // still the same route (offline, the reroute failed)
    }

    /// LB-077: parked or drifting, each reroute is a new route id.
    func testRerouteLoopIsSilent() {
        var c = RerouteCue()
        XCTAssertNotNil(off(&c, 1, start, 0))
        for i in 2...30 { XCTAssertNil(off(&c, i, i % 2 == 0 ? near : start, Double(i * 10))) }
    }

    func testSecondMissedTurnIsSaid() {
        var c = RerouteCue()
        XCTAssertNotNil(off(&c, 1, start, 0))
        XCTAssertNotNil(off(&c, 2, far, 30))
    }

    func testFastJumpsAreSilent() {
        var c = RerouteCue()
        XCTAssertNotNil(off(&c, 1, start, 0))
        XCTAssertNil(off(&c, 2, far, 5))  // a GPS jump, or two reroutes in a few seconds
    }

    func testMuteAlertsOnlyAndReset() {
        var c = RerouteCue()
        XCTAssertEqual(off(&c, 1, start, 0, muted: true)?.audible, false)
        c.reset()
        XCTAssertEqual(off(&c, 1, start, 1, alertsOnly: true)?.audible, false)
    }
}
