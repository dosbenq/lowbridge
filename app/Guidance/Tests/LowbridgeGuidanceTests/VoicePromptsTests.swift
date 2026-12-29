import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class VoicePromptsTests: XCTestCase {
    func testSpeakable() {
        XCTAssertEqual(VoicePrompt.speakable("Merge onto I-40 E"), "Merge onto I 40 east")
        XCTAssertEqual(VoicePrompt.speakable("Take exit 4A toward NC-147 / US-15 W"), "Take exit 4A toward N C 147 / U S 15 west")
        XCTAssertEqual(VoicePrompt.speakable("Turn left onto West Chapel Hill Street"), "Turn left onto West Chapel Hill Street")
    }

    /// NAV-6: how US routes are read out.
    func testSpeakableUSRoutes() {
        XCTAssertEqual(VoicePrompt.speakable("Take exit 168B for SR-520 toward Bellevue"), "Take exit 168B for State Route 520 toward Bellevue")
        XCTAssertEqual(VoicePrompt.speakable("Keep left onto TX-183 TEXpress"), "Keep left onto Texas 183 TEXpress")
        XCTAssertEqual(VoicePrompt.speakable("Merge onto CA-110 S"), "Merge onto California 110 south")
        XCTAssertEqual(VoicePrompt.speakable("Take exit 22A-E for I-678"), "Take exit 22 A through E for I 678")
        XCTAssertEqual(VoicePrompt.speakable("Take exit 1-1E for NY-878 E"), "Take exit 1-1E for New York 878 east")
    }

    private func man(_ type: String, _ text: String, dist: Double) -> Maneuver {
        let j: [String: Any] = ["type": type, "location": ["lat": 0, "lon": 0], "geometry_index": 0, "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": dist,
                                "duration_s": 0, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "", "instruction": text, "road": "", "distance_before_m": 0]
        return try! JSONDecoder().decode(Maneuver.self, from: JSONSerialization.data(withJSONObject: j))
    }

    func testChainedManeuvers() {
        let a = man("turn", "Turn right onto Main Street", dist: 120), b = man("turn", "Turn left onto 2nd Avenue", dist: 900)
        XCTAssertEqual(VoicePrompt.chained(a, next: b, legSpeed: 8), "Turn right onto Main Street, then turn left onto 2nd Avenue")
        XCTAssertEqual(VoicePrompt.chained(man("turn", "Turn right", dist: 400), next: b, legSpeed: 8), "Turn right")  // far apart
        XCTAssertEqual(VoicePrompt.chained(man("keep", "Keep left for I-35E", dist: 250), next: b, legSpeed: 28), "Keep left for I-35E, then turn left onto 2nd Avenue")  // 250 m is 9 s at 28 m/s
        XCTAssertEqual(VoicePrompt.chained(a, next: man("arrive", "You have arrived", dist: 0), legSpeed: 8), a.instruction)  // the arrival says itself
    }

    func testLongLegRoadIsTheRefWhenThereIsOne() {
        var m = man("turn", "Turn left onto West Park Street", dist: 85_000)
        m.road = "West Park Street"; m.ref = "US 89;MT 56"
        XCTAssertEqual(VoicePrompt.legRoad(m), "US-89")
        m.ref = ""
        XCTAssertEqual(VoicePrompt.legRoad(m), "West Park Street")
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
        XCTAssertEqual(VoicePrompt.thresholds(legSpeed: 27), [3219, 1609, 324])  // highway
        XCTAssertEqual(VoicePrompt.thresholds(legSpeed: 15), [805, 135])          // arterial
        XCTAssertEqual(VoicePrompt.thresholds(legSpeed: 7), [250, 60])            // city
    }

    /// The last prompt is the same number of seconds ahead at any speed, within limits, and earlier for a long sentence.
    func testLastPromptFollowsTheCarsSpeed() {
        func near(_ leg: Double, _ v: Double?, talk: Double = 0) -> Double { VoicePrompt.stages(legSpeed: leg, speed: v, talk_s: talk).last!.distance_m }
        XCTAssertEqual(near(29, 31), 372)           // 70 mph: 12 s
        XCTAssertEqual(near(29, 31, talk: 6), 465)  // three seconds more to say it
        XCTAssertEqual(near(29, 4), 200)            // jammed: not left to the last moment
        XCTAssertEqual(near(15, 20), 180)           // main road at 45 mph
        XCTAssertEqual(near(8, 0), 60)              // stopped at a light
        XCTAssertEqual(near(8, nil), 60)
        XCTAssertEqual(near(8, 31), 372)            // far over the planned speed: as a freeway
    }

    func testContinueIsSilentAndMergeIsSaidOnce() {
        XCTAssertTrue(VoicePrompt.stages(type: "continue", legSpeed: 15).isEmpty)
        XCTAssertEqual(VoicePrompt.stages(type: "merge", legSpeed: 27).map(\.stage), [.now])
    }

    private func guidance(_ pattern: String) -> LaneGuidance {  // "*" preferred, "." not
        let lanes: [[String: Any]] = pattern.map { ["indications": ["through"], "valid": $0 == "*", "preferred": $0 == "*"] }
        let j: [String: Any] = ["lanes": lanes, "starts_at_m": 100, "source": "osm_turn_lanes"]
        return try! JSONDecoder().decode(LaneGuidance.self, from: JSONSerialization.data(withJSONObject: j))
    }

    func testLaneWords() {
        func say(_ p: String) -> String? { VoicePrompt.lanes(guidance(p)) }
        XCTAssertEqual(say("..**"), "the right 2 lanes")
        XCTAssertEqual(say("*..."), "the left lane")
        XCTAssertEqual(say(".*."), "the middle lane")
        XCTAssertEqual(say("..*."), "the second lane from the right")
        XCTAssertEqual(say(".**."), "the middle 2 lanes")
        XCTAssertNil(say("***"))   // any lane will do
        XCTAssertNil(say("*.*"))   // not side by side: nothing simple to say
        XCTAssertNil(say("..."))
        XCTAssertNil(say("*"))
    }

    private func exit(_ text: String, _ pattern: String, type: String = "off_ramp") -> Maneuver {
        var m = man(type, text, dist: 900)
        m.lane_guidance = guidance(pattern)
        return m
    }

    func testLanesAreSpokenWithTheExit() {
        func say(_ m: Maneuver, _ d: Double) -> String { VoicePrompt.sentence(m, next: nil, legSpeed: 29, d: d) }
        let m = exit("Take exit 4A toward Raleigh", "..**")
        XCTAssertEqual(say(m, 800), "Use the right 2 lanes to take exit 4A toward Raleigh")
        XCTAssertEqual(say(m, 3219), "Take exit 4A toward Raleigh")  // too far out for lanes
        XCTAssertEqual(say(exit("Keep right to take exit 5 for I-40 E", ".*", type: "keep"), 300), "Use the right lane to take exit 5 for I-40 E")
        XCTAssertEqual(say(exit("Keep left for I-5 N", "**..", type: "fork"), 300), "Use the left 2 lanes to keep left for I-5 N")
        XCTAssertEqual(say(exit("Turn left onto Main Street", "*.", type: "turn"), 100), "Use the left lane to turn left onto Main Street")
        XCTAssertEqual(say(exit("Merge onto I-40", "*.", type: "merge"), 100), "Merge onto I-40")
    }

    /// The engine's newer wording (#396) with lanes and ramps.
    func testLanesAtTheEndOfTheRoadAndAtAFork() {
        func say(_ m: Maneuver) -> String { VoicePrompt.sentence(m, next: nil, legSpeed: 15, d: 100) }
        XCTAssertEqual(say(exit("At the end of the road, turn left onto Main Street", "*.", type: "turn")), "At the end of the road, use the left lane to turn left onto Main Street")
        XCTAssertEqual(say(exit("Keep right at the fork to take exit 5 for I-40 E", ".*", type: "fork")), "Use the right lane to take exit 5 for I-40 E")
        XCTAssertEqual(say(exit("Keep left at the fork for I-5 N", "**..", type: "fork")), "Use the left 2 lanes to keep left at the fork for I-5 N")
        XCTAssertEqual(VoicePrompt.brief("Turn right onto the I-85 / US-15 ramp"), "Turn right onto the I-85 ramp")
        XCTAssertEqual(VoicePrompt.brief("Take the NC-147 / US-15 ramp on the right"), "Take the NC-147 ramp on the right")
    }

    /// Far out, the last prompt keeps its distance: a bare "Take exit 4A" a quarter mile early can be taken for the exit before it.
    func testTheLastPromptSaysHowFarWhenItIsFar() {
        func say(_ d: Double, _ v: Double) -> String? {
            var p = VoicePrompter()
            _ = p.update(route: 1, step: 1, type: "off_ramp", instruction: "Take exit 4A", legSpeed: v, toStep_m: 700)
            return p.update(route: 1, step: 1, type: "off_ramp", instruction: "Take exit 4A", legSpeed: v, toStep_m: d)?.text
        }
        XCTAssertEqual(say(345, 29), "In a quarter mile, take exit 4A")
        XCTAssertEqual(say(58, 8), "Take exit 4A")
    }

    func testStayOnWithLanes() {
        XCTAssertEqual(VoicePrompt.sentence(exit("Keep right to stay on 9th Avenue", "..**", type: "keep"), next: nil, legSpeed: 15, d: 100), "Use the right 2 lanes to stay on 9th Avenue")
        XCTAssertEqual(VoicePrompt.brief("Keep left to stay on I-40 E / I-85 S"), "Keep left to stay on I-40 E")
    }

    func testSignListsAreShortenedForSpeech() {
        XCTAssertEqual(VoicePrompt.brief("Take exit 8A for VA-27 toward Pentagon South Parking / Washington Boulevard / South Arlington Ridge Road"),
                       "Take exit 8A for VA-27 toward Pentagon South Parking and Washington Boulevard")
        XCTAssertEqual(VoicePrompt.brief("Merge onto I-395 S / US-1"), "Merge onto I-395 S")
        XCTAssertEqual(VoicePrompt.brief("Keep left for I-35E / US-77"), "Keep left for I-35E and US-77")
        XCTAssertEqual(VoicePrompt.brief("Turn left"), "Turn left")
    }

    func testThenIsLeftOutOfTheFarPromptsAndShortWhenTheFirstIsLong() {
        let a = man("turn", "Turn right onto North Martin Luther King Junior Boulevard", dist: 100), b = man("turn", "Turn left onto 2nd Avenue", dist: 900)
        XCTAssertEqual(VoicePrompt.sentence(a, next: b, legSpeed: 8, d: 100), "Turn right onto North Martin Luther King Junior Boulevard, then turn left")
        XCTAssertEqual(VoicePrompt.sentence(a, next: b, legSpeed: 8, d: 1600), "Turn right onto North Martin Luther King Junior Boulevard")
        XCTAssertEqual(VoicePrompt.chained(man("off_ramp", "Take exit 5", dist: 100), next: man("merge", "Merge onto I-40", dist: 900), legSpeed: 29), "Take exit 5")
        XCTAssertEqual(VoicePrompt.chained(man("roundabout", "At the roundabout, take the 1st exit", dist: 100),
                                           next: man("roundabout", "At the roundabout, take the 2nd exit", dist: 90), legSpeed: 8),
                       "At the roundabout, take the 1st exit, then at the next roundabout, take the 2nd exit")
    }

    func testHighwayPromptDistances() {
        var p = VoicePrompter()
        let said = [4000.0, 3300, 3100, 2000, 1600, 900, 700, 320, 100].map { say(&p, d: $0, speed: 27)?.text }
        XCTAssertEqual(said, [nil, nil, "In 2 miles, take exit 4A", nil, "In 1 mile, take exit 4A", nil, nil, "In a quarter mile, take exit 4A", nil])
    }

    func testCityPromptDistances() {
        var p = VoicePrompter()
        let said = [400.0, 260, 240, 100, 55, 20].map { say(&p, d: $0, speed: 7)?.text }
        XCTAssertEqual(said, [nil, nil, "In 800 feet, take exit 4A", nil, "Take exit 4A", nil])
    }

    func testFirstSightMidLeg() {
        var s = Set<VoicePrompt.Stage>(); let hw = VoicePrompt.stages(legSpeed: 27)
        XCTAssertEqual(VoicePrompt.due(stages: hw, spoken: &s, d: 500), .oneMile)  // 2 mi skipped, the next one spoken with the real distance
        XCTAssertNil(VoicePrompt.due(stages: hw, spoken: &s, d: 400))
        XCTAssertEqual(VoicePrompt.due(stages: hw, spoken: &s, d: 320), .now)
        XCTAssertNil(VoicePrompt.due(stages: hw, spoken: &s, d: 100))
        s = []
        XCTAssertNil(VoicePrompt.due(stages: hw, spoken: &s, d: 1610))  // just above the mile: spoken next fix
        XCTAssertEqual(VoicePrompt.due(stages: hw, spoken: &s, d: 1590), .oneMile)
    }

    /// The last prompt's distance moves with the speed; once said, nothing from farther out follows it.
    func testNothingFartherFollowsTheLastPrompt() {
        var p = VoicePrompter()
        let say = { (d: Double, v: Double) in p.update(route: 1, step: 1, type: "turn", instruction: "Turn left", legSpeed: 8, speed_mps: v, toStep_m: d)?.text }
        XCTAssertEqual(say(55, 8), "Turn left")
        XCTAssertNil(say(54, 25))  // the road now reads as a faster kind: its far prompts are not owed
        XCTAssertNil(say(50, 0))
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

    /// The engine writes the arrival for the approach ("Destination ahead"); the spoken line on arrival stays "You have arrived".
    func testArrivalIsSpokenAsArrived() {
        func said(_ instruction: String, _ type: String) -> String {
            VoicePrompt.text(instruction: instruction, type: type, threshold: 60, last: true, d: 40)
        }
        XCTAssertEqual(said("Destination ahead", "arrive"), "You have arrived")
        XCTAssertEqual(said(ArrivalSide.spoken(instruction: "Destination ahead", side: .left), "arrive"),
                       "You have arrived. Your destination is on the left")
        XCTAssertEqual(said("Stop 1 ahead: Duke Chapel", "arrive_waypoint"), "You have arrived at stop 1, Duke Chapel")
        XCTAssertEqual(said("Stop 12 ahead", "arrive_waypoint"), "You have arrived at stop 12")
        XCTAssertEqual(VoicePrompt.arrivalLine("You have arrived"), "You have arrived")  // a route from an older engine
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

    /// LB-077: parked at the start with GPS drift, the car "leaves" the route, a reroute follows, and every new route
    /// said "Turn left" again. The same sentence on a new route, with the car still where it was said, is spoken once.
    func testStationaryRerouteLoopSpeaksOnce() {
        var p = VoicePrompter()
        let start = GeoPoint(latitude: 35.9940, longitude: -78.8986)
        let jitter = (0..<8).map { GeoPoint(latitude: start.latitude + Double($0 % 3) * 0.0001, longitude: start.longitude + Double($0 % 2) * 0.0001) }
        var spoken: [String] = []
        for (i, at) in jitter.enumerated() {  // a reroute (new route id) on every other fix
            let r = p.update(route: 1 + i / 2, step: 1, type: "turn", instruction: "Turn left", legSpeed: 7, toStep_m: 40, at: at)
            if let r { spoken.append(r.text) }
        }
        XCTAssertEqual(spoken, ["Turn left"])
    }

    /// The same, when the reroutes alternate between sentences: each is spoken once, not once per alternation.
    func testAlternatingRerouteSentencesSpeakOnce() {
        var p = VoicePrompter()
        let at = GeoPoint(latitude: 35.9940, longitude: -78.8986)
        let said = (0..<8).compactMap { i in
            p.update(route: i + 1, step: 1, type: "turn", instruction: i % 2 == 0 ? "Turn left" : "Make a U-turn", legSpeed: 7, toStep_m: 40, at: at)?.text
        }
        XCTAssertEqual(said, ["Turn left", "Make a U-turn"])
    }

    /// The loop guard must not swallow real changes: the car has driven on, or the new route says something else.
    func testRerouteStillSpeaksAfterMovingOrWithNewInstruction() {
        var p = VoicePrompter()
        let a = GeoPoint(latitude: 35.9940, longitude: -78.8986)
        let far = GeoPoint(latitude: 35.9960, longitude: -78.8986)  // about 220 m north
        func say(_ route: Int, _ text: String, _ at: GeoPoint?) -> String? {
            p.update(route: route, step: 1, type: "turn", instruction: text, legSpeed: 7, toStep_m: 40, at: at)?.text
        }
        XCTAssertEqual(say(1, "Turn left", a), "Turn left")
        XCTAssertNil(say(2, "Turn left", a))
        XCTAssertEqual(say(3, "Turn right", a), "Turn right")   // different instruction
        XCTAssertEqual(say(4, "Turn right", far), "Turn right")  // drove on
        XCTAssertEqual(say(5, "Turn right", nil), "Turn right")  // no position: the old behaviour
    }

    /// Jittering fixes around a threshold, speed about 0, on one route: each cue once.
    func testJitterOnOneRouteSpeaksEachCueOnce() {
        var p = VoicePrompter()
        let said = [262.0, 249, 251, 248, 252, 247, 61, 59, 62, 58, 61].compactMap { say(&p, d: $0, speed: 7)?.text }
        XCTAssertEqual(said, ["In 800 feet, take exit 4A", "Take exit 4A"])
    }

    /// A reroute that fails leaves the old route: once back on it the driver is told again.
    func testSpeaksAgainBackOnTheOldRoute() {
        var p = VoicePrompter()
        XCTAssertNil(say(&p, d: 400, speed: 7))
        p.onOffRoute()
        XCTAssertNil(say(&p, d: 240, speed: 7))
        p.onBackOnRoute()
        XCTAssertNotNil(say(&p, d: 230, speed: 7))
    }

    /// A silent "continue" must not eat the warning for the turn right after it.
    func testLooksPastAContinue() {
        var p = VoicePrompter()
        var before = man("turn", "Turn right", dist: 500), name = man("continue", "Continue onto Broadway", dist: 60)
        before.duration_s = 50; name.duration_s = 6
        let ms = [man("depart", "Head north", dist: 300), before, name, man("turn", "Turn left onto Main Street", dist: 400)]
        XCTAssertEqual(p.guide(route: 1, maneuvers: ms, step: 2, toStep_m: 150, speed_mps: 10, at: nil, arrivalSide: nil)?.text, "In 800 feet, turn left onto Main Street")
        XCTAssertNil(p.guide(route: 1, maneuvers: ms, step: 3, toStep_m: 200, speed_mps: 10, at: nil, arrivalSide: nil))  // the same turn, already told
    }

    func testFreewayExitWithLanesIsSaidAtHalfAMileToo() {
        XCTAssertEqual(VoicePrompt.stages(legSpeed: 29, lanes: true).map(\.stage), [.twoMiles, .oneMile, .ahead, .now])
        XCTAssertEqual(VoicePrompt.stages(legSpeed: 29).map(\.stage), [.twoMiles, .oneMile, .now])
    }

    func testNotStartedWhenTheNextPromptWouldCutItOff() {
        var s = Set<VoicePrompt.Stage>(); let city = VoicePrompt.stages(legSpeed: 10)  // 250 and 70 m
        XCTAssertNil(VoicePrompt.due(stages: city, spoken: &s, d: 100, talking_m: 40))
        s = []
        XCTAssertEqual(VoicePrompt.due(stages: city, spoken: &s, d: 120, talking_m: 40), .ahead)
    }

    func testAMiddleLaneIsSaidOnlyWhereTheMapHasTheLanes() {
        let m = exit("Keep right for I-5 N", ".*.", type: "fork")  // lanes mapped 100 m back
        XCTAssertEqual(VoicePrompt.sentence(m, next: nil, legSpeed: 29, d: 700), "Keep right for I-5 N")
        XCTAssertEqual(VoicePrompt.sentence(m, next: nil, legSpeed: 29, d: 200), "Keep right for I-5 N")  // not before the mapped lanes (Astra)
        XCTAssertEqual(VoicePrompt.sentence(m, next: nil, legSpeed: 29, d: 90), "Use the middle lane to keep right for I-5 N")
    }

    func testSaysWhichWayToStart() {
        var start = man("depart", "Head north on State Street", dist: 500), turn = man("turn", "Turn left onto Main Street", dist: 400)
        start.road = "State Street"; start.duration_s = 50
        turn.duration_s = 40
        let ms = [start, turn, man("arrive", "Destination ahead", dist: 0)]
        var p = VoicePrompter()
        XCTAssertEqual(p.guide(route: 1, maneuvers: ms, step: 1, toStep_m: 495, speed_mps: 0, at: nil, arrivalSide: nil)?.text, "Head north on State Street")
        XCTAssertEqual(p.guide(route: 1, maneuvers: ms, step: 1, toStep_m: 240, speed_mps: 8, at: nil, arrivalSide: nil)?.text, "In 800 feet, turn left onto Main Street")
        // not again after a reroute, and again on the next drive
        XCTAssertNil(p.guide(route: 2, maneuvers: ms, step: 1, toStep_m: 495, speed_mps: 8, at: nil, arrivalSide: nil))
        p.stop()
        XCTAssertNotNil(p.guide(route: 3, maneuvers: ms, step: 1, toStep_m: 495, speed_mps: 0, at: nil, arrivalSide: nil))
    }

    func testTheFirstTurnAlreadyDueIsSaidAlone() {
        var start = man("depart", "Head north on State Street", dist: 50)
        start.road = "State Street"; start.duration_s = 8
        let ms = [start, man("turn", "Turn left", dist: 400), man("arrive", "Destination ahead", dist: 0)]
        var p = VoicePrompter()
        XCTAssertEqual(p.guide(route: 1, maneuvers: ms, step: 1, toStep_m: 48, speed_mps: 3, at: nil, arrivalSide: nil)?.text, "Turn left")
    }

    private func say(_ p: inout VoicePrompter, route: Int = 1, step: Int = 1, d: Double, speed: Double) -> SpokenPrompt? {
        p.update(route: route, step: step, type: "off_ramp", instruction: "Take exit 4A", legSpeed: speed, toStep_m: d)
    }
}

/// What whole simulated drives showed (guidance audit).
final class VoiceDriveAuditTests: XCTestCase {
    private func man(_ type: String, _ text: String, dist: Double, secs: Double, road: String = "") -> Maneuver {
        let j: [String: Any] = ["type": type, "location": ["lat": 0, "lon": 0], "geometry_index": 0, "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": dist,
                                "duration_s": secs, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "", "instruction": text, "road": road, "distance_before_m": 0]
        return try! JSONDecoder().decode(Maneuver.self, from: JSONSerialization.data(withJSONObject: j))
    }

    /// Astra, Dec 24: the merge is reached on a slow ramp and left at speed, so the exit right after it is told at the merge.
    func testAnExitSoonAfterAMergeIsChainedByTheSpeedBetweenThem() {
        let merge = man("merge", "Merge onto I-635", dist: 280, secs: 10), exit = man("off_ramp", "Take exit 18B", dist: 600, secs: 20)
        XCTAssertEqual(VoicePrompt.chained(merge, next: exit, legSpeed: 13), "Merge onto I-635, then take exit 18B")
        XCTAssertEqual(VoicePrompt.chained(man("merge", "Merge onto I-635", dist: 280, secs: 40), next: exit, legSpeed: 13), "Merge onto I-635")
    }

    func testArrivalIsSaidAtThePlace() {
        XCTAssertEqual(VoicePrompt.stages(type: "arrive", legSpeed: 12, speed: 25).map(\.distance_m), [50])
        XCTAssertEqual(VoicePrompt.stages(type: "arrive", legSpeed: 12, speed: 5).map(\.distance_m), [35])
    }

    func testDirectionOnly() {
        XCTAssertEqual(VoicePrompt.directionOnly("Turn left onto Main Street"), "Turn left")
        XCTAssertEqual(VoicePrompt.directionOnly("At the end of the road, turn right onto Oak Avenue"), "Turn right")
        XCTAssertEqual(VoicePrompt.directionOnly("Keep right to stay on 9th Avenue"), "Keep right")
        XCTAssertEqual(VoicePrompt.directionOnly("Keep left at the fork for I-85 toward Durham"), "Keep left at the fork")
    }

    /// A turn a few metres after the one before: only the direction, not a sentence that ends past it.
    func testATurnOnTopOfTheCarIsToldByItsDirection() {
        var p = VoicePrompter()
        let ms = [man("depart", "Head north", dist: 500, secs: 50), man("turn", "Turn right onto A Street", dist: 5, secs: 1),
                  man("turn", "Turn left onto Martin Luther King Junior Boulevard", dist: 400, secs: 40), man("arrive", "Destination ahead", dist: 0, secs: 0)]
        XCTAssertEqual(p.guide(route: 1, maneuvers: ms, step: 2, toStep_m: 5, speed_mps: 8, at: nil, arrivalSide: nil)?.text, "Turn left")
    }

    func testLeavingAStopTheWayItWasReachedIsSaidOnce() {
        var stop = man("arrive_waypoint", "Stop 1 ahead", dist: 0, secs: 0), leave = man("depart", "Head south", dist: 600, secs: 60)
        stop.bearing_before_deg = 0; leave.bearing_after_deg = 178
        let ms = [man("depart", "Head north", dist: 500, secs: 50), stop, leave, man("turn", "Turn left onto Main Street", dist: 300, secs: 30), man("arrive", "Destination ahead", dist: 0, secs: 0)]
        var p = VoicePrompter()
        XCTAssertEqual(p.guide(route: 1, maneuvers: ms, step: 3, toStep_m: 598, speed_mps: 4, at: nil, arrivalSide: nil)?.text, "Head back the way you came")
        XCTAssertNil(p.guide(route: 1, maneuvers: ms, step: 3, toStep_m: 595, speed_mps: 4, at: nil, arrivalSide: nil))
        var straight = ms
        straight[2].bearing_after_deg = 10  // on the same way: nothing to say
        p.stop()
        XCTAssertNil(p.guide(route: 1, maneuvers: straight, step: 3, toStep_m: 598, speed_mps: 4, at: nil, arrivalSide: nil))
    }

    func testAShortWordAtTheRampWhenTheLastPromptWasFarBack() {
        var exit = man("off_ramp", "Take exit 284 toward Airport Boulevard", dist: 400, secs: 20)
        exit.exit_ref = "284"
        let ms = [man("depart", "Head north", dist: 3000, secs: 100), exit, man("arrive", "Destination ahead", dist: 0, secs: 0)]
        var p = VoicePrompter()
        func say(_ d: Double) -> String? { p.guide(route: 1, maneuvers: ms, step: 1, toStep_m: d, speed_mps: 30, at: nil, arrivalSide: nil)?.text }
        XCTAssertNotNil(say(360))
        XCTAssertNil(say(200))
        XCTAssertEqual(say(85), "Take exit 284 now")
        XCTAssertNil(say(55))
        var slow = VoicePrompter()  // braking for the ramp: still said early enough to act on
        XCTAssertNotNil(slow.guide(route: 1, maneuvers: ms, step: 1, toStep_m: 290, speed_mps: 25, at: nil, arrivalSide: nil))
        XCTAssertEqual(slow.guide(route: 1, maneuvers: ms, step: 1, toStep_m: 68, speed_mps: 10, at: nil, arrivalSide: nil)?.text, "Take exit 284 now")
    }

    func testAForkJustToldIsNotToldAgainUntilTheCarIsCloseToIt() {
        let ms = [man("depart", "Head north", dist: 320, secs: 23), man("fork", "Keep left at the fork toward the airport", dist: 900, secs: 60),
                  man("arrive", "Destination ahead", dist: 0, secs: 0)]
        var p = VoicePrompter()
        func say(_ d: Double) -> String? { p.guide(route: 1, maneuvers: ms, step: 1, toStep_m: d, speed_mps: 14, at: nil, arrivalSide: nil)?.text }
        XCTAssertNotNil(say(318))
        XCTAssertNil(say(220))
        XCTAssertNil(say(150))
        XCTAssertNotNil(say(95))
    }

    func testATurnNamedAfterThenIsNotToldAgainUntilItIsDue() {
        let ms = [man("depart", "Head north", dist: 800, secs: 80), man("turn", "Turn right onto A Street", dist: 110, secs: 11),
                  man("turn", "Turn left onto B Street", dist: 900, secs: 90), man("arrive", "Destination ahead", dist: 0, secs: 0)]
        var p = VoicePrompter()
        XCTAssertEqual(p.guide(route: 1, maneuvers: ms, step: 1, toStep_m: 65, speed_mps: 10, at: nil, arrivalSide: nil)?.text,
                       "Turn right onto A Street, then turn left onto B Street")
        XCTAssertNil(p.guide(route: 1, maneuvers: ms, step: 2, toStep_m: 108, speed_mps: 10, at: nil, arrivalSide: nil))
        XCTAssertEqual(p.guide(route: 1, maneuvers: ms, step: 2, toStep_m: 55, speed_mps: 10, at: nil, arrivalSide: nil)?.text, "Turn left onto B Street")
    }

    func testAFarPromptThatWouldRunIntoTheTurnOneIsSkipped() {  // "In 350 feet, turn right onto Pickett Road", then the same at once
        func first(_ d: Double) -> String? {
            var p = VoicePrompter()
            return p.update(route: 1, step: 1, type: "turn", instruction: "Turn right onto Pickett Road", legSpeed: 11.2, talk_s: 6 / 2.7, toStep_m: d)?.text
        }
        let near = VoicePrompt.stages(legSpeed: 11.2, talk_s: 6 / 2.7).last!.distance_m
        XCTAssertNil(first(near + 11.2 * (6 / 2.7 + 2)))
        XCTAssertNotNil(first(near + 11.2 * (6 / 2.7 + 3)))
    }

    func testTheStartIsNotSaidOverTheFirstTurn() {
        func heard(_ toTurn: Double) -> String? {
            let ms = [man("depart", "Head west on Nation Avenue", dist: toTurn, secs: toTurn / 9, road: "Nation Avenue"),
                      man("turn", "Turn left onto James Street", dist: 400, secs: 36), man("arrive", "Destination ahead", dist: 0, secs: 0)]
            var p = VoicePrompter()
            return p.guide(route: 1, maneuvers: ms, step: 1, toStep_m: toTurn, speed_mps: 9, at: nil, arrivalSide: nil)?.text
        }
        XCTAssertEqual(heard(105), "Head west on Nation Avenue")  // no room for the farther prompt after it: the turn is said at its point
        XCTAssertNil(heard(75))                                    // the turn is due before the start could be said
        XCTAssertEqual(heard(240)?.hasPrefix("Head west on Nation Avenue. In "), true)
    }

    func testThenDoesNotRepeatAtTheEndOfTheRoad() {
        let first = man("turn", "Turn right onto Vineyard Street", dist: 100, secs: 9)
        let next = man("turn", "At the end of the road, turn left onto Chapel Hill Road", dist: 400, secs: 36)
        XCTAssertEqual(VoicePrompt.chained(first, next: next, legSpeed: 11), "Turn right onto Vineyard Street, then turn left onto Chapel Hill Road")
    }

    func testALetterBehindAPikeIsADirection() {
        XCTAssertEqual(VoicePrompt.speakable("Take the Mass Pike W ramp"), "Take the Mass Pike W ramp")  // no end of a name: left alone
        XCTAssertEqual(VoicePrompt.speakable("Merge onto Mass Pike W"), "Merge onto Mass Pike west")
        XCTAssertEqual(VoicePrompt.speakable("Take the exit for US-90 Business E toward Lafayette"), "Take the exit for U S 90 Business east toward Lafayette")
        XCTAssertEqual(VoicePrompt.speakable("Turn left onto County Highway E"), "Turn left onto County Highway E")  // Wisconsin names its roads by letter
    }

    /// Beginner only: one thing at a time, and a sign is read out once.
    func testPlainPromptsForANewDriver() {
        func plain(_ s: String, _ again: Bool = false) -> String { VoicePrompt.plain(s, again: again) }
        let exit = "In 1 mile, take exit 67 for State Route 482 east toward Universal Boulevard"
        XCTAssertEqual(plain(exit), exit)
        XCTAssertEqual(plain(exit, true), "In 1 mile, take exit 67")
        XCTAssertEqual(plain("In half a mile, take the exit for I 59 south toward New Orleans", true), "In half a mile, take the exit for I 59 south")  // no number: the road is all there is to go by
        XCTAssertEqual(plain("In 800 feet, turn right onto Elm Street, then use the left 2 lanes to turn left onto Main Street"), "In 800 feet, turn right onto Elm Street, then turn left")
        XCTAssertEqual(plain("Continue on Elm Street for 2.5 miles, then at the end of the road, turn right onto Main Street"), "Continue on Elm Street for 2 and a half miles, then at the end of the road, turn right")
        XCTAssertEqual(plain("Turn left onto Main Street"), "Turn left onto Main Street")
    }
}
