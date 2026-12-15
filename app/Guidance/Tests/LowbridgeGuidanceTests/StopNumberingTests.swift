import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-105: a reroute between stops 1 and 2 leaves one stop; the engine calls it "stop 1", the trip calls it stop 2.
final class StopNumberingTests: XCTestCase {
    /// A north-bound route of 11 vertices with `arrive_waypoint` at vertex 5, as the engine returns it after a reroute.
    func rerouted(stopText: String) throws -> (Route, [GeoPoint]) {
        let coords = (0...10).map { [-78.9, 35.0 + Double($0) * 0.001] }
        func m(_ type: String, _ idx: Int, _ text: String) -> [String: Any] {
            ["type": type, "location": ["lat": coords[idx][1], "lon": -78.9], "geometry_index": idx,
             "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": 0, "duration_s": 50,
             "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "",
             "instruction": text, "road": "", "distance_before_m": 0]
        }
        let json: [String: Any] = [
            "distance_m": 1112, "duration_s": 100, "geometry": ["type": "LineString", "coordinates": coords],
            "snapped_origin": ["lat": 35.0, "lon": -78.9], "snapped_destination": ["lat": 35.01, "lon": -78.9],
            "maneuvers": [m("depart", 0, "Head north"), m("arrive_waypoint", 5, stopText), m("arrive", 10, "You have arrived")], "warnings": [],
        ]
        let route = try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: json))
        return (route, coords.map { GeoPoint(latitude: $0[1], longitude: $0[0]) })
    }

    func testRerouteKeepsOriginalStopNumber() throws {
        let (engineRoute, line) = try rerouted(stopText: "You have arrived at stop 1, Duke Chapel")  // what was stop 2
        let route = engineRoute.numberingStops(from: 1)  // stop 1 was reached before the reroute
        XCTAssertEqual(route.maneuvers[1].instruction, "You have arrived at stop 2, Duke Chapel")
        XCTAssertEqual(route.maneuvers[2].instruction, "You have arrived")

        var tracker = RouteTracker(route: route, line: line, stopOffset: 1)
        let near = try XCTUnwrap(tracker.update(GeoPoint(latitude: 35.0049, longitude: -78.9)))
        XCTAssertEqual(near.stopArrival, 2)  // the card says "Stop 2"

        var prompter = VoicePrompter()
        let m = route.maneuvers[1]
        let spoken = [250.0, 60, 10].compactMap {
            prompter.update(route: 2, step: 1, type: m.type, instruction: m.instruction, legSpeed: 7, toStep_m: $0)?.text
        }
        XCTAssertEqual(spoken, ["You have arrived at stop 2, Duke Chapel"])
    }

    func testNoOffsetChangesNothingAndNamesAreSafe() throws {
        let (r, _) = try rerouted(stopText: "You have arrived at stop 1, Bus stop 1")
        XCTAssertEqual(r.numberingStops(from: 0).maneuvers[1].instruction, "You have arrived at stop 1, Bus stop 1")
        XCTAssertEqual(r.numberingStops(from: 2).maneuvers[1].instruction, "You have arrived at stop 3, Bus stop 1")  // only the engine's number moves
        let (unnamed, _) = try rerouted(stopText: "You have arrived at stop 1")
        XCTAssertEqual(unnamed.numberingStops(from: 1).maneuvers[1].instruction, "You have arrived at stop 2")
    }
}
