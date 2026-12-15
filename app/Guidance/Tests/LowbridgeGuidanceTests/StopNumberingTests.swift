import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-105 / #121: a reroute between stops 1 and 2 leaves one stop. The app sends its original number 2, and the engine echoes it as
/// `waypoint_number` and in the instruction; the card reads the structured field, so nothing rewrites English text.
final class StopNumberingTests: XCTestCase {
    /// A north-bound route of 11 vertices with `arrive_waypoint` at vertex 5, as the engine returns it after a reroute.
    func rerouted(stopText: String, number: Int? = 2) throws -> (Route, [GeoPoint]) {
        let coords = (0...10).map { [-78.9, 35.0 + Double($0) * 0.001] }
        func m(_ type: String, _ idx: Int, _ text: String) -> [String: Any] {
            ["type": type, "location": ["lat": coords[idx][1], "lon": -78.9], "geometry_index": idx,
             "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": 0, "duration_s": 50,
             "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "",
             "instruction": text, "road": "", "distance_before_m": 0]
        }
        var stop = m("arrive_waypoint", 5, stopText)
        if let number { stop["waypoint_index"] = 0; stop["waypoint_number"] = number; stop["waypoint_label"] = "Duke Chapel" }
        let json: [String: Any] = [
            "distance_m": 1112, "duration_s": 100, "geometry": ["type": "LineString", "coordinates": coords],
            "snapped_origin": ["lat": 35.0, "lon": -78.9], "snapped_destination": ["lat": 35.01, "lon": -78.9],
            "maneuvers": [m("depart", 0, "Head north"), stop, m("arrive", 10, "You have arrived")], "warnings": [],
        ]
        let route = try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: json))
        return (route, coords.map { GeoPoint(latitude: $0[1], longitude: $0[0]) })
    }

    func testRerouteCardAndSpeechUseTheEnginesStopNumber() throws {
        let (route, line) = try rerouted(stopText: "You have arrived at stop 2, Duke Chapel")
        XCTAssertEqual(route.maneuvers[1].waypoint_number, 2)
        var tracker = RouteTracker(route: route, line: line)
        let near = try XCTUnwrap(tracker.update(GeoPoint(latitude: 35.0049, longitude: -78.9)))
        XCTAssertEqual(near.stopArrival, 2)  // the card says "Stop 2", read from the structured field

        var prompter = VoicePrompter()
        let m = route.maneuvers[1]
        let spoken = [250.0, 60, 10].compactMap {
            prompter.update(route: 2, step: 1, type: m.type, instruction: m.instruction, legSpeed: 7, toStep_m: $0)?.text
        }
        XCTAssertEqual(spoken, ["You have arrived at stop 2, Duke Chapel"])
    }

    /// The card number comes from the field, not from the instruction text: a localized instruction changes nothing.
    func testCardIgnoresInstructionWording() throws {
        let (route, line) = try rerouted(stopText: "Vous etes arrive a l'arret 2, Duke Chapel")
        var tracker = RouteTracker(route: route, line: line)
        XCTAssertEqual(try XCTUnwrap(tracker.update(GeoPoint(latitude: 35.0049, longitude: -78.9))).stopArrival, 2)
    }

    /// An engine response without the field (older engine) still counts stops from the route, as before.
    func testFallsBackToCountingWithoutTheField() throws {
        let (route, line) = try rerouted(stopText: "You have arrived at stop 1, Duke Chapel", number: nil)
        var tracker = RouteTracker(route: route, line: line)
        XCTAssertEqual(try XCTUnwrap(tracker.update(GeoPoint(latitude: 35.0049, longitude: -78.9))).stopArrival, 1)
    }
}

/// #161: any recompute while navigating keeps the trip's own numbers, not only a reroute.
final class RecomputeNumberingTests: XCTestCase {
    /// Stop 1 reached, then a stop is added: the two remaining stops are sent as 2 and 3, so the next arrivals say stop 2 and stop 3.
    func testAddingAStopAfterStopOneKeepsOriginalNumbers() {
        XCTAssertEqual(StopNumbering.numbers(reached: 1, count: 2), [2, 3])
        XCTAssertEqual(StopNumbering.numbers(reached: 0, count: 3), [1, 2, 3])
        XCTAssertEqual(StopNumbering.numbers(reached: 2, count: 0), [])
    }

    /// A route with stop 1 behind the tracker counts it as passed; a route without stops counts none.
    func testPassedCountsArrivalsBehindTheStep() throws {
        let (route, _) = try StopNumberingTests.helper().rerouted(stopText: "You have arrived at stop 2, Duke Chapel")
        XCTAssertEqual(StopNumbering.passed(route: route, step: 1), 0)
        XCTAssertEqual(StopNumbering.passed(route: route, step: 2), 1)
        XCTAssertEqual(StopNumbering.passed(route: nil, step: 5), 0)
    }
}

/// #161 follow-up: stop A reached, stop D added, then B reached: numbers stay the trip's and A is not routed again.
final class RecomputeBookkeepingTests: XCTestCase {
    func testReachedThenAddedThenNextReached() {
        var stops = ["A", "B", "C"], reached = 0
        // Stop A reached, then D is added: the request goes through B, C, D numbered 2, 3, 4.
        stops.append("D")
        let passed1 = 1
        XCTAssertEqual(Array(stops.dropFirst(passed1)), ["B", "C", "D"])
        XCTAssertEqual(StopNumbering.numbers(reached: reached + passed1, count: 3), [2, 3, 4])
        StopNumbering.commit(passed: passed1, stops: &stops, reached: &reached)
        XCTAssertEqual(stops, ["B", "C", "D"]); XCTAssertEqual(reached, 1)
        // Next recompute after B was reached (the new route's step is past one arrival): C, D numbered 3, 4; A and B are gone.
        let passed2 = 1
        XCTAssertEqual(Array(stops.dropFirst(passed2)), ["C", "D"])
        XCTAssertEqual(StopNumbering.numbers(reached: reached + passed2, count: 2), [3, 4])
        StopNumbering.commit(passed: passed2, stops: &stops, reached: &reached)
        XCTAssertEqual(stops, ["C", "D"]); XCTAssertEqual(reached, 2)
    }

    func testCommitClampsToTheStopsLeft() {
        var stops = ["A"], reached = 0
        StopNumbering.commit(passed: 3, stops: &stops, reached: &reached)
        XCTAssertEqual(stops, []); XCTAssertEqual(reached, 1)
    }
}
