import XCTest
@testable import LowbridgeGuidance

final class VoicePromptsTests: XCTestCase {
    func testSpeakable() {
        XCTAssertEqual(VoicePrompt.speakable("Merge onto I-40 E"), "Merge onto I 40 east")
        XCTAssertEqual(VoicePrompt.speakable("Take exit 4A toward NC-147 / US-15 W"), "Take exit 4A toward N C 147 / U S 15 west")
        XCTAssertEqual(VoicePrompt.speakable("Turn left onto West Chapel Hill Street"), "Turn left onto West Chapel Hill Street")
    }

    func testDistanceWording() {
        let d = [3219, 805, 402, 1609, 250, 60].map { VoicePrompt.distance(Double($0)) }
        XCTAssertEqual(d, ["2 miles", "half a mile", "a quarter mile", "1 mile", "800 feet", "200 feet"])
    }

    func testText() {
        let ex = "Take exit 4A toward Chapel Hill Street"
        XCTAssertEqual(VoicePrompt.text(instruction: ex, type: "off_ramp", threshold: 805, last: false, d: 800), "In half a mile, take exit 4A toward Chapel Hill Street")
        XCTAssertEqual(VoicePrompt.text(instruction: ex, type: "off_ramp", threshold: 200, last: true, d: 190), ex)
        XCTAssertEqual(VoicePrompt.text(instruction: "Turn left onto Main Street", type: "turn", threshold: 805, last: false, d: 300), "In 1000 feet, turn left onto Main Street")  // first sighted close in
        XCTAssertEqual(VoicePrompt.text(instruction: "You have arrived", type: "arrive", threshold: 250, last: false, d: 240), "You have arrived")
        XCTAssertEqual(VoicePrompt.text(instruction: "You have arrived at stop 1, Duke Chapel", type: "arrive_waypoint", threshold: 250, last: false, d: 240),
                      "You have arrived at stop 1, Duke Chapel")  // LB-051
    }

    func testThresholdsBySpeed() {
        XCTAssertEqual(VoicePrompt.thresholds(legSpeed: 27), [3219, 805, 200])  // highway
        XCTAssertEqual(VoicePrompt.thresholds(legSpeed: 15), [805, 120])        // arterial
        XCTAssertEqual(VoicePrompt.thresholds(legSpeed: 7), [250, 60])          // city
    }

    func testHighwayPromptDistances() {
        var p = VoicePrompter()
        let said = [4000.0, 3300, 3100, 2000, 900, 700, 400, 190, 100].map { say(&p, d: $0, speed: 27)?.text }
        XCTAssertEqual(said, [nil, nil, "In 2 miles, take exit 4A", nil, nil, "In half a mile, take exit 4A", nil, "Take exit 4A", nil])
    }

    func testCityPromptDistances() {
        var p = VoicePrompter()
        let said = [400.0, 260, 240, 100, 55, 20].map { say(&p, d: $0, speed: 7)?.text }
        XCTAssertEqual(said, [nil, nil, "In 800 feet, take exit 4A", nil, "Take exit 4A", nil])
    }

    func testFirstSightMidLeg() {
        var s = Set<Double>(); let hw = VoicePrompt.thresholds(legSpeed: 27)
        XCTAssertEqual(VoicePrompt.due(thresholds: hw, spoken: &s, d: 500), 805)  // 2 mi skipped, half mile spoken
        XCTAssertNil(VoicePrompt.due(thresholds: hw, spoken: &s, d: 400))
        s = []
        XCTAssertNil(VoicePrompt.due(thresholds: hw, spoken: &s, d: 806))  // just above the half mile: spoken next fix
        XCTAssertEqual(VoicePrompt.due(thresholds: hw, spoken: &s, d: 790), 805)
    }

    /// LB-028: the snap steps back across a corner, so an earlier maneuver is current again; it must not repeat.
    func testNoRepeatWhenSnapStepsBack() {
        var p = VoicePrompter()
        XCTAssertNotNil(say(&p, step: 2, d: 240, speed: 7))
        XCTAssertNotNil(say(&p, step: 3, d: 240, speed: 7))
        XCTAssertNil(say(&p, step: 2, d: 76, speed: 7))   // back to 2 at 76 m (a later threshold than the 250 spoken): the 60 m one is not due yet
        XCTAssertNil(say(&p, step: 2, d: 240, speed: 7))  // 250 m already used for this maneuver
        XCTAssertNil(say(&p, step: 3, d: 240, speed: 7))
    }

    /// LB-051: a stop is announced once, however the fixes jitter around it or the snap hops back across it.
    func testStopAnnouncedOnce() {
        var p = VoicePrompter()
        let say = { (step: Int, d: Double) in
            p.update(route: 1, step: step, type: "arrive_waypoint", instruction: "You have arrived at stop 1, Duke Chapel", legSpeed: 7, toStep_m: d)?.text }
        let spoken = [(1, 80.0), (1, 58), (1, 62), (1, 45), (1, 3), (1, 15), (1, 58), (1, 9), (1, 30)].compactMap { say($0.0, $0.1) }
        XCTAssertEqual(spoken, ["You have arrived at stop 1, Duke Chapel"])
    }

    /// LB-058: "You have arrived" was spoken at every threshold (2 mi, half a mile, 200 m) and again as GPS jittered near the end.
    func testArrivalAnnouncedOnce() {
        var p = VoicePrompter()
        let say = { (d: Double) in
            p.update(route: 1, step: 3, type: "arrive", instruction: "You have arrived", legSpeed: 25, toStep_m: d)?.text }
        let spoken = [4000.0, 3000, 2000, 800, 700, 190, 150, 210, 120, 30, 60, 25].compactMap { say($0) }
        XCTAssertEqual(spoken, ["You have arrived"])
    }

    func testRerouteStartsOver() {
        var p = VoicePrompter()
        XCTAssertNotNil(say(&p, route: 1, d: 240, speed: 7))
        XCTAssertNil(say(&p, route: 1, d: 230, speed: 7))
        XCTAssertNotNil(say(&p, route: 2, d: 240, speed: 7))  // new route: nothing spoken
        _ = say(&p, route: 2, d: 100, speed: 7)
        p.reset(for: 2)
        XCTAssertNotNil(say(&p, route: 2, d: 240, speed: 7))
    }

    /// LB-036: off-route silences the old route (the "turn left onto Jackson Street" that came just before a reroute).
    func testOffRouteSuppressesStalePromptUntilReroute() {
        var p = VoicePrompter()
        XCTAssertNil(say(&p, route: 1, d: 400, speed: 7))
        p.onOffRoute()
        XCTAssertNil(say(&p, route: 1, d: 240, speed: 7))  // would have been spoken: stale
        XCTAssertNil(say(&p, route: 1, d: 55, speed: 7))
        p.reset(for: 2)
        XCTAssertEqual(say(&p, route: 2, d: 240, speed: 7)?.text, "In 800 feet, take exit 4A")  // new route speaks
    }

    func testOffRouteThenNewRouteIDSpeaksWithoutExplicitReset() {
        var p = VoicePrompter()
        XCTAssertNil(say(&p, route: 1, d: 400, speed: 7))
        p.onOffRoute()
        XCTAssertNil(say(&p, route: 1, d: 240, speed: 7))
        XCTAssertNotNil(say(&p, route: 2, d: 240, speed: 7))
    }

    func testMuteConsumesButIsNotAudible() {
        var p = VoicePrompter()
        p.muted = true
        XCTAssertEqual(say(&p, d: 240, speed: 7), SpokenPrompt(text: "In 800 feet, take exit 4A", audible: false))
        p.muted = false
        XCTAssertNil(say(&p, d: 230, speed: 7))  // the muted prompt was used up
        XCTAssertEqual(say(&p, d: 55, speed: 7)?.audible, true)
    }

    private func say(_ p: inout VoicePrompter, route: Int = 1, step: Int = 1, d: Double, speed: Double) -> SpokenPrompt? {
        p.update(route: route, step: step, type: "off_ramp", instruction: "Take exit 4A", legSpeed: speed, toStep_m: d)
    }
}
