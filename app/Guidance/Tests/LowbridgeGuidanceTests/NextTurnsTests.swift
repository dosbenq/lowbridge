import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

/// What the driver reads and hears about the turn after this one.
final class NextTurnsTests: XCTestCase {
    private func man(_ type: String, _ text: String, dist: Double, secs: Double = 0, road: String = "", mod: String? = nil, exit: String = "") -> Maneuver {
        var j: [String: Any] = ["type": type, "location": ["lat": 0, "lon": 0], "geometry_index": 0, "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": dist,
                                "duration_s": secs > 0 ? secs : dist / 10, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": exit,
                                "instruction": text, "road": road, "distance_before_m": 0]
        j["modifier"] = mod
        return try! JSONDecoder().decode(Maneuver.self, from: JSONSerialization.data(withJSONObject: j))
    }

    /// depart, a right turn, a new street name 400 m on, a left 500 m after that, then the destination.
    private var trip: [Maneuver] {
        [man("depart", "Head north on State Street", dist: 300, road: "State Street"),
         man("turn", "Turn right onto Main Street", dist: 400, road: "Main Street", mod: "right"),
         man("continue", "Continue onto Broadway", dist: 500, road: "Broadway", mod: "straight"),
         man("turn", "Turn left onto Oak Street", dist: 100, road: "Oak Street", mod: "left"),
         man("turn", "Turn right onto Elm Street", dist: 2000, road: "Elm Street", mod: "right"),
         man("arrive", "Destination ahead", dist: 0)]
    }

    func testTheTurnAfterIsAlwaysThereAndANewNameIsNotATurn() throws {
        let n = try XCTUnwrap(NextTurns.of(trip, step: 1, toStep_m: 100))
        XCTAssertEqual(n.index, 1)
        XCTAssertEqual(n.toTurn_m, 100)
        XCTAssertEqual(n.then, NextTurns.Then(index: 3, gap_m: 900, words: "Left on Oak Street", close: false))
        // Past the right turn the engine's next maneuver is the new name: the header shows the left turn, with the whole way to it.
        let past = try XCTUnwrap(NextTurns.of(trip, step: 2, toStep_m: 350))
        XCTAssertEqual(past.index, 3)
        XCTAssertEqual(past.toTurn_m, 850)
        XCTAssertEqual(past.then, NextTurns.Then(index: 4, gap_m: 100, words: "Right on Elm Street", close: true))
        XCTAssertFalse(past.then!.rightAway)
    }

    func testTheEndOfTheTrip() throws {
        XCTAssertEqual(NextTurns.of(trip, step: 4, toStep_m: 50)?.then?.words, "Your destination")
        XCTAssertNil(NextTurns.of(trip, step: 5, toStep_m: 50)?.then)
        XCTAssertNil(NextTurns.of(trip, step: 4, toStep_m: 50, endIsDestination: false)?.then)  // the end of a first stretch
        XCTAssertNil(NextTurns.of([], step: 0, toStep_m: 0))
    }

    func testShortWords() {
        let ms = [man("turn", "Bear left onto A", dist: 1, road: "A", mod: "slight_left"), man("off_ramp", "Take exit 279", dist: 1, mod: "slight_right", exit: "279"),
                  man("merge", "Merge onto I-40 E", dist: 1, road: "I-40 E"), man("on_ramp", "Take the I-40 ramp", dist: 1, mod: "slight_right"),
                  man("keep", "Keep left for I-85", dist: 1, mod: "slight_left"), man("turn", "Turn left", dist: 1, mod: "left"),
                  man("arrive_waypoint", "Stop 1 ahead", dist: 1)]
        XCTAssertEqual(ms.indices.map { NextTurns.words(ms, $0) },
                       ["Bear left on A", "Exit 279", "Merge onto I-40 E", "Ramp on the right", "Keep left", "Left", "Stop 1"])
    }

    func testARoadNumberKeepsItsDirectionWhenTheRowWraps() {
        XCTAssertEqual(NextTurns.wrapping("Merge onto I-90 W / I-94 W"), "Merge onto I-90\u{00a0}W\u{00a0}/ I-94\u{00a0}W")
        XCTAssertEqual(NextTurns.wrapping("Left on N Elm Street"), "Left on N Elm Street")  // not after a number: an ordinary word
    }

    func testSaidOnceTheTurnIsBehind() {
        var p = VoicePrompter()
        let ms = trip
        // Still in the junction after the right turn: nothing yet.
        XCTAssertNil(p.preview(route: 1, maneuvers: ms, upcoming: 2, toStep_m: 390, speed_mps: 10))
        XCTAssertEqual(p.preview(route: 1, maneuvers: ms, upcoming: 2, toStep_m: 360, speed_mps: 10)?.text,
                       "In half a mile, turn left onto Oak Street")  // 860 m: the rest of this stretch and the new name's
        XCTAssertNil(p.preview(route: 1, maneuvers: ms, upcoming: 2, toStep_m: 300, speed_mps: 10))  // once
        XCTAssertNil(p.preview(route: 1, maneuvers: ms, upcoming: 3, toStep_m: 450, speed_mps: 10))  // and not again after the new name
    }

    func testTheDriveStillGetsTheUsualPromptAfterThePreview() {
        var p = VoicePrompter()
        let ms = trip
        var heard: [String] = []
        for d in stride(from: 890.0, through: 20, by: -10) {
            let step = d > 500 ? 2 : 3, to = d > 500 ? d - 500 : d
            if let s = p.guide(route: 1, maneuvers: ms, step: step, toStep_m: to, speed_mps: 10, at: nil, arrivalSide: nil) { heard.append(s.text) }
        }
        XCTAssertEqual(heard, ["In half a mile, turn left onto Oak Street", "In 800 feet, turn left onto Oak Street, then turn right onto Elm Street",
                               "Turn left onto Oak Street, then turn right onto Elm Street"])
    }

    func testNotWhenThePromptIsAboutToSayIt() {
        var p = VoicePrompter()
        let ms = [man("depart", "Head north", dist: 300), man("turn", "Turn right", dist: 320, mod: "right"), man("turn", "Turn left onto Oak Street", dist: 500, road: "Oak Street", mod: "left")]
        XCTAssertNil(p.preview(route: 1, maneuvers: ms, upcoming: 2, toStep_m: 280, speed_mps: 10))  // the 800 ft prompt is 3 s off
    }

    func testALongHighwayLegNamesTheRoadAndWhatEndsIt() {
        var p = VoicePrompter()
        var on = man("merge", "Merge onto I-40 W", dist: 40_234, secs: 1400, road: "I-40 W"); on.ref = "I 40"
        let ms = [man("depart", "Head north", dist: 300), on, man("off_ramp", "Take exit 279 for NC-54 toward Chapel Hill", dist: 500, mod: "slight_right", exit: "279")]
        XCTAssertEqual(p.preview(route: 1, maneuvers: ms, upcoming: 2, toStep_m: 40_000, speed_mps: 29)?.text, "Continue on I 40 for 25 miles, then take exit 279")
    }

    func testTheDestinationAndStops() {
        let ms = trip
        var p = VoicePrompter()
        XCTAssertEqual(p.preview(route: 1, maneuvers: ms, upcoming: 5, toStep_m: 1700, speed_mps: 10)?.text, "Your destination is 1 mile ahead")
        var first = VoicePrompter()
        XCTAssertNil(first.preview(route: 1, maneuvers: ms, upcoming: 5, toStep_m: 1700, speed_mps: 10, endIsDestination: false))
        var muted = VoicePrompter(); muted.muted = true
        XCTAssertEqual(muted.preview(route: 1, maneuvers: ms, upcoming: 5, toStep_m: 1700, speed_mps: 10)?.audible, false)
    }

    func testARerouteInPlaceDoesNotRepeatIt() {
        var p = VoicePrompter()
        let here = GeoPoint(latitude: 36, longitude: -79)
        XCTAssertNotNil(p.preview(route: 1, maneuvers: trip, upcoming: 2, toStep_m: 360, speed_mps: 10, at: here))
        XCTAssertNil(p.preview(route: 2, maneuvers: trip, upcoming: 2, toStep_m: 360, speed_mps: 10, at: here))
    }

    func testSayItAgain() {
        XCTAssertEqual(VoicePrompt.again(trip, step: 2, toStep_m: 360), "In half a mile, turn left onto Oak Street. Then, after 350 feet, turn right onto Elm Street")
        XCTAssertEqual(VoicePrompt.again(trip, step: 4, toStep_m: 100), "Turn right onto Elm Street. Your destination is 1 mile after that")
        XCTAssertEqual(VoicePrompt.again(trip, step: 5, toStep_m: 1700), "Your destination is 1 mile ahead")
        XCTAssertNil(VoicePrompt.again(trip, step: 0, toStep_m: 0))
    }
}
