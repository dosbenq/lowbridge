import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class DriveHeaderTests: XCTestCase {
    /// Lanes left to right: the indications of each, and whether the maneuver can use it.
    private func lanes(_ l: [(String, Bool)]) -> LaneGuidance {
        let body = l.map { "{\"indications\":[\"\($0.0.split(separator: ";").joined(separator: "\",\""))\"],\"valid\":\($0.1),\"preferred\":\($0.1),\"active_indication\":null}" }
        return try! JSONDecoder().decode(LaneGuidance.self, from: Data("{\"lanes\":[\(body.joined(separator: ","))],\"starts_at_m\":100,\"source\":\"osm_turn_lanes\"}".utf8))
    }

    func testTurnLaneAtTheEdge() {
        let g = lanes([("left", false), ("through", false), ("right", true)])
        XCTAssertEqual(LaneRow.phrase(g, type: "turn", modifier: "right"), "Right turn lane")
        XCTAssertEqual(LaneRow.phrase(lanes([("left", true), ("left", true), ("through", false)]), type: "turn", modifier: "left"), "Left turn lanes")
        // a lane that also goes through is not a turn lane
        XCTAssertEqual(LaneRow.phrase(lanes([("left", false), ("through;right", true)]), type: "turn", modifier: "right"), "Use the right lane")
    }

    func testExitsAndForksKeepToTheSide() {
        let g = lanes([("through", false), ("through", false), ("slight_right", true)])
        XCTAssertEqual(LaneRow.phrase(g, type: "off_ramp", modifier: "slight_right"), "Keep right")
        XCTAssertEqual(LaneRow.phrase(lanes([("slight_left", true), ("through", false)]), type: "fork", modifier: "slight_left"), "Keep left")
    }

    func testMiddleLanes() {
        XCTAssertEqual(LaneRow.phrase(lanes([("left", false), ("through", true), ("right", false)]), type: "continue", modifier: "straight"), "Use the middle lane")
        XCTAssertEqual(LaneRow.phrase(lanes([("left", false), ("through", true), ("through", true), ("right", false)]), type: "continue", modifier: "straight"), "Use lanes 2 to 3 of 4")
    }

    func testTheLaneTheNextTurnSetsApartIsNamed() {
        func g(_ l: [(String, Bool, Bool)]) -> LaneGuidance {
            let body = l.map { "{\"indications\":[\"\($0.0)\"],\"valid\":\($0.1),\"preferred\":\($0.2),\"active_indication\":null}" }
            return try! JSONDecoder().decode(LaneGuidance.self, from: Data("{\"lanes\":[\(body.joined(separator: ","))],\"starts_at_m\":100,\"source\":\"osm_turn_lanes\"}".utf8))
        }
        XCTAssertEqual(LaneRow.phrase(g([("through", false, false), ("right", true, true), ("right", true, false)]), type: "turn", modifier: "right"), "Take the left of the 2 right turn lanes")
        XCTAssertEqual(LaneRow.phrase(g([("through", false, false), ("slight_right", true, false), ("slight_right", true, true)]), type: "off_ramp", modifier: "slight_right"), "Take the right of the 2 exit lanes")
        XCTAssertEqual(LaneRow.phrase(g([("left", true, true), ("left", true, false)]), type: "turn", modifier: "left"), "Take the left lane")
        XCTAssertEqual(LaneRow.phrase(lanes([("through", false), ("through", false), ("through", true), ("right", false)]), type: "continue", modifier: "straight"), "Use the second lane from the right")
    }

    func testNothingToChooseSaysNothing() {
        XCTAssertNil(LaneRow.phrase(lanes([("through", true), ("right", true)]), type: "turn", modifier: "right"))  // every lane
        XCTAssertNil(LaneRow.phrase(lanes([("through", false), ("right", false)]), type: "turn", modifier: "right"))  // none marked
        XCTAssertNil(LaneRow.phrase(lanes([("left", true), ("through", false), ("right", true)]), type: "continue", modifier: "straight"))  // apart
    }

    private func moment(_ kind: DriveMoment.Kind, _ side: CoachSide = .right, control: DriveMoment.Control = .none, exit: String = "") -> DriveMoment {
        var m = DriveMoment(kind: kind, at_m: 500, step: 2)
        m.side = side; m.control = control; m.exitNumber = exit
        return m
    }

    func testLookLineNamesWhatToObserve() {
        XCTAssertEqual(LookLine.text(moment(.turn)), "people, then cars from the left")
        XCTAssertEqual(LookLine.text(moment(.turn, .left)), "oncoming cars, then people")
        XCTAssertEqual(LookLine.text(moment(.turn, control: .stop)), "cars both ways at the stop sign")
        XCTAssertEqual(LookLine.text(moment(.exit, exit: "4A")), "the Exit 4A sign")
    }

    func testNoLookLineWithoutSomethingKnownToLookFor() {
        XCTAssertNil(LookLine.text(moment(.exit)))  // no exit number on the map: no sign is claimed
        XCTAssertNil(LookLine.text(moment(.merge)))
        XCTAssertNil(LookLine.text(moment(.split)))
        var bear = moment(.turn); bear.slight = true
        XCTAssertNil(LookLine.text(bear))
    }

    /// The line never tells the driver to go.
    func testNeverSaysItIsSafe() {
        for kind in [DriveMoment.Kind.turn, .uTurn, .roundabout, .exit] {
            for side in [CoachSide.left, .right, .both] {
                for control in [DriveMoment.Control.none, .light, .stop, .allWay, .yield] {
                    let t = LookLine.text(moment(kind, side, control: control, exit: "7"))?.lowercased() ?? ""
                    for word in ["safe", "clear", "go now", "proceed", "crosswalk"] { XCTAssertFalse(t.contains(word), t) }
                }
            }
        }
    }

    func testOnlyNearTheManeuver() {
        let ms = [moment(.turn)]
        XCTAssertNotNil(LookLine.text(moments: ms, step: 2, toStep_m: LookLine.turnWithin_m))
        XCTAssertNil(LookLine.text(moments: ms, step: 2, toStep_m: LookLine.turnWithin_m + 1))
        XCTAssertNil(LookLine.text(moments: ms, step: 3, toStep_m: 10))
        XCTAssertNotNil(LookLine.text(moments: [moment(.exit, exit: "4A")], step: 2, toStep_m: 390))
    }
}
