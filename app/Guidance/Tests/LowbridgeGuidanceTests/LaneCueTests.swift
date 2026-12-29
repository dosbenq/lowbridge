import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class LaneCueTests: XCTestCase {
    /// A route with one turn at 1000 m from the start, built from JSON as the engine writes it.
    private func route(turn: String = "right", lanes: String = "null", advice: String = "null", after: String = "null", traps: String = "[]", trapAt: Double = 0) throws -> Route {
        let geo = [0, trapAt, 2000].map { "[-78.9,\(35.9 + $0 / 111_195)]" }.joined(separator: ",")  // metres north along the line
        func man(_ type: String, _ mod: String, _ extra: String = "") -> String {
            "{\"type\":\"\(type)\",\"modifier\":\"\(mod)\",\"location\":{\"lat\":35.9,\"lon\":-78.9},\"geometry_index\":0,\"bearing_before_deg\":0,\"bearing_after_deg\":0," +
            "\"distance_m\":1000,\"duration_s\":90,\"street_name\":\"\",\"ref\":\"\",\"destination\":\"\",\"destination_ref\":\"\",\"exit_ref\":\"\",\"instruction\":\"Turn\",\"road\":\"\",\"distance_before_m\":1000\(extra)}"
        }
        let turnExtra = ",\"lane_guidance\":\(lanes),\"lane_advice\":\(advice),\"lane_after\":\(after)"
        let json = "{\"distance_m\":2000,\"duration_s\":180,\"geometry\":{\"type\":\"LineString\",\"coordinates\":[\(geo)]}," +
            "\"snapped_origin\":{\"lat\":35.9,\"lon\":-78.9},\"snapped_destination\":{\"lat\":35.92,\"lon\":-78.9},\"warnings\":[],\"lane_traps\":\(traps)," +
            "\"maneuvers\":[\(man("depart", "straight")),\(man("turn", turn, turnExtra)),\(man("arrive", "straight"))]}"
        return try JSONDecoder().decode(Route.self, from: Data(json.utf8))
    }
    /// The line runs 0.018 degrees north (2001.5 m by the route line); a trap `at` metres along it, as a vertex of that line.
    private func trap(at: Double, side: String = "right", kind: String = "turns_off") -> String {
        "[{\"distance_m\":\(at),\"geometry_index\":1,\"location\":{\"lat\":35.9,\"lon\":-78.9},\"kind\":\"\(kind)\",\"side\":\"\(side)\",\"count\":1,\"lanes\":[[\"through\"],[\"through\"],[\"right\"]]}]"
    }
    private let turnLanes = """
        {"lanes":[{"indications":["through"],"valid":false,"preferred":false,"active_indication":null},{"indications":["right"],"valid":true,"preferred":true,"active_indication":"right"},{"indications":["right"],"valid":true,"preferred":false,"active_indication":"right"}],"starts_at_m":200,"source":"osm_turn_lanes"}
        """
    private func cue(_ r: Route, travelled t: Double, speed: Double = 0) -> LaneCue? {
        LaneCues(route: r).cue(step: 1, toStep_m: 1000 - t, remaining_m: 2000 - t, speed_mps: speed)
    }

    func testPaintedLanesMarkTheOneToTake() throws {
        let r = try route(lanes: turnLanes)
        let c = try XCTUnwrap(cue(r, travelled: 500))
        XCTAssertEqual(c.cells.map(\.use), [.other, .take, .also])
        XCTAssertEqual(c.words, "Take the left of the 2 right turn lanes")
        XCTAssertNil(c.spoken, "the turn prompt names the lane")
        XCTAssertNil(cue(r, travelled: 100), "still more than half a mile off")
    }

    func testNoPaintedLanesGivesTheLikelySide() throws {
        let r = try route(advice: "{\"side\":\"right\",\"lanes\":3,\"center_turn_lane\":false}")
        let c = try XCTUnwrap(cue(r, travelled: 500))
        XCTAssertEqual(c.cells.map(\.use), [.other, .other, .likely])
        XCTAssertEqual(c.words, "Look for a right-turn lane")
        XCTAssertEqual(c.detail, "If there is none, use the right lane")
        let exit = LaneCue.advice(LaneAdvice(side: "right", lanes: 3, center_turn_lane: false), turn: false)
        XCTAssertEqual(exit.words, "Likely the right lane", "an exit has no turn lane to look for")
        let centre = try XCTUnwrap(cue(try route(turn: "left", advice: "{\"side\":\"left\",\"lanes\":1,\"center_turn_lane\":true}"), travelled: 500))
        XCTAssertEqual(centre.cells.map(\.use), [.likely, .other])
        XCTAssertEqual(centre.words, "Use the center turn lane if marked")
    }

    func testAfterTheTurn() throws {
        let c = try XCTUnwrap(cue(try route(after: "\"left\""), travelled: 700))
        XCTAssertEqual(c.words, "After the turn, move left")
        XCTAssertTrue(c.cells.isEmpty)
        XCTAssertNil(cue(try route(after: "\"left\""), travelled: 500))
        XCTAssertEqual(cue(try route(lanes: turnLanes, after: "\"left\""), travelled: 700)?.detail, "After the turn, move left")
    }

    func testALaneThatLeavesComesBeforeTheTurnsLanes() throws {
        let r = try route(turn: "left", lanes: turnLanes, traps: trap(at: 600), trapAt: 600)
        let c = try XCTUnwrap(cue(r, travelled: 400))
        XCTAssertTrue(c.warns)
        XCTAssertEqual(c.cells.map(\.use), [.also, .also, .avoid])
        XCTAssertEqual(c.words, "Stay out of the right lane")
        XCTAssertEqual(c.detail, "It turns off ahead")
        XCTAssertEqual(c.away_m, 200, accuracy: 1)
        XCTAssertFalse(try XCTUnwrap(cue(r, travelled: 250)).warns, "350 m off at walking pace: not yet")
        XCTAssertTrue(try XCTUnwrap(cue(r, travelled: 250, speed: 25)).warns, "at highway speed it is time")
        XCTAssertFalse(try XCTUnwrap(cue(r, travelled: 620)).warns, "passed")
    }

    func testALaneThatLeavesBeforeATurnToThatSide() throws {
        let c = try XCTUnwrap(cue(try route(traps: trap(at: 850), trapAt: 850), travelled: 700))
        XCTAssertEqual(c.detail, "It turns off before your right turn")
        XCTAssertNil(cue(try route(traps: trap(at: 995), trapAt: 995), travelled: 900), "it leaves at the turn itself")
        XCTAssertEqual(cue(try route(traps: trap(at: 850, kind: "ends"), trapAt: 850), travelled: 700)?.spoken, "The right lane ends before your right turn.")
        // the same side half a mile past the lane that ends, as at an exit just after a ramp joins
        let exit = try XCTUnwrap(cue(try route(turn: "right", traps: trap(at: 500, kind: "ends"), trapAt: 500), travelled: 350))
        XCTAssertEqual(exit.detail, "It ends before your right turn")
        XCTAssertEqual(try XCTUnwrap(cue(try route(turn: "left", traps: trap(at: 500, kind: "ends"), trapAt: 500), travelled: 350)).detail, "It ends ahead")
    }

    func testNothingSendsTheDriverIntoALaneThatLeavesBeforeTheTurn() throws {
        let rightLane = """
            {"lanes":[{"indications":["through"],"valid":false,"preferred":false,"active_indication":null},{"indications":["through"],"valid":false,"preferred":false,"active_indication":null},{"indications":["right"],"valid":true,"preferred":true,"active_indication":"right"}],"starts_at_m":400,"source":"osm_turn_lanes"}
            """
        let r = try route(lanes: rightLane, traps: trap(at: 600), trapAt: 600)
        // 750 m from a right turn, the right lane leaves in 350 m: the warning, not "right lane"
        XCTAssertTrue(try XCTUnwrap(cue(r, travelled: 250)).warns)
        XCTAssertEqual(LaneCues(route: r).trapSides(toStep_m: 750, remaining_m: 1750), ["right"])
        let m = r.maneuvers[1]
        XCTAssertEqual(VoicePrompt.sentence(m, next: nil, legSpeed: 15, d: 750), "Use the right lane to turn")
        XCTAssertEqual(VoicePrompt.sentence(m, next: nil, legSpeed: 15, d: 750, avoid: ["right"]), "Turn")
        XCTAssertEqual(VoicePrompt.sentence(m, next: nil, legSpeed: 15, d: 750, avoid: ["left"]), "Use the right lane to turn")
        XCTAssertEqual(VoicePrompt.again(r.maneuvers, step: 1, toStep_m: 750, avoid: ["right"])?.contains("right lane"), false)
        // past it, the turn's lanes are back
        XCTAssertEqual(LaneCues(route: r).trapSides(toStep_m: 380, remaining_m: 1380), [])
        XCTAssertEqual(try XCTUnwrap(cue(r, travelled: 620)).cells.map(\.use), [.other, .other, .take])
    }

    func testEachCueIsSaidOnceWhenNearAndNotOverAnotherPrompt() throws {
        let r = try route(turn: "left", traps: trap(at: 600), trapAt: 600)
        var v = LaneCueVoice()
        XCTAssertNil(v.due(cue(r, travelled: 320), route: 1, busy: false), "shown from 300 m, said from 200 m")
        XCTAssertNil(v.due(cue(r, travelled: 420), route: 1, busy: true))
        XCTAssertEqual(v.due(cue(r, travelled: 430), route: 1, busy: false), "Stay out of the right lane. It turns off ahead.")
        XCTAssertNil(v.due(cue(r, travelled: 450), route: 1, busy: false))
        XCTAssertNotNil(v.due(cue(r, travelled: 450), route: 2, busy: false), "a new route says it again")
    }
}
