import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// A straight route north: 41 vertices 55.6 m apart (2.22 km), an exit at vertex 20 (1112 m) with a lane moment and a corridor, a turn at vertex 30 with a turn corridor, arrive at 40.
final class LaneStageTests: XCTestCase {
    static let lat0 = 35.0, lon = -78.9, step = 0.0005  // 55.6 m

    func makeRoute(approach_m: Double = 1000, moments: [Int] = [1], kind: String = "exit") throws -> Route {
        let coords = (0...40).map { [Self.lon, Self.lat0 + Double($0) * Self.step] }
        func m(_ type: String, _ idx: Int) -> [String: Any] {
            ["type": type, "location": ["lat": coords[idx][1], "lon": Self.lon], "geometry_index": idx,
             "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": 0, "duration_s": 10,
             "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "4A",
             "instruction": type, "road": "", "distance_before_m": 0]
        }
        func moment(_ i: Int) -> [String: Any] {
            ["maneuver_index": i, "kind": "exit", "location": ["lat": 35.01, "lon": Self.lon], "road": "", "exit_ref": "4A",
             "lane_count": 3, "target_lanes": [2], "side": "right", "start_before_m": 800, "chained_to_previous": false,
             "phrase": "right lane from 0.5 mi"]
        }
        func corridor(_ i: Int, _ kind: String) -> [String: Any] {
            ["maneuver_index": i, "kind": kind, "level": "full", "lane_width_m": 3.6, "approach_m": approach_m, "after_m": 300,
             "target_lanes": [2], "lanes": [], "markings": [], "arrows": [], "osm_way_ids": []]
        }
        let json: [String: Any] = [
            "distance_m": 2224, "duration_s": 100, "geometry": ["type": "LineString", "coordinates": coords],
            "snapped_origin": ["lat": Self.lat0, "lon": Self.lon], "snapped_destination": ["lat": Self.lat0 + 0.02, "lon": Self.lon],
            "maneuvers": [m("depart", 0), m("off_ramp", 20), m("turn", 30), m("arrive", 40)], "warnings": [],
            "lane_moments": moments.map(moment), "lane_corridors": [corridor(1, kind), corridor(2, "turn")],
        ]
        return try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// `remaining_m` for a point `d` metres along the route.
    func at(_ p: LaneStagePlanner, _ d: Double) -> Double { p.length_m - d }

    func testWindowFrom805BeforeTo150After() throws {
        let p = LaneStagePlanner(route: try makeRoute())
        let exit = 20 * p.length_m / 40
        XCTAssertNil(p.state(remaining_m: at(p, exit - 810), confidence: 1))
        let s = try XCTUnwrap(p.state(remaining_m: at(p, exit - 800), confidence: 1))
        XCTAssertEqual(s.maneuverIndex, 1)
        XCTAssertEqual(s.corridorIndex, 0)
        XCTAssertEqual(s.phrase, "right lane from 0.5 mi")
        XCTAssertTrue(s.showLanes)
        XCTAssertNotNil(p.state(remaining_m: at(p, exit + 140), confidence: 1))  // past the exit: still easing out
        XCTAssertNil(p.state(remaining_m: at(p, exit + 160), confidence: 1))
    }

    func testEightyPercentRule() throws {
        let p = LaneStagePlanner(route: try makeRoute())
        let d = at(p, 20 * p.length_m / 40 - 300)
        XCTAssertTrue(try XCTUnwrap(p.state(remaining_m: d, confidence: 0.8)).showLanes)
        let low = try XCTUnwrap(p.state(remaining_m: d, confidence: 0.79))
        XCTAssertFalse(low.showLanes)  // no lanes, but the stage (and its phrase) is still there
        XCTAssertEqual(low.phrase, "right lane from 0.5 mi")
        XCTAssertFalse(try XCTUnwrap(p.state(remaining_m: d, confidence: nil)).showLanes)  // unknown: no lanes
    }

    func testShortCorridorStartsLater() throws {
        let p = LaneStagePlanner(route: try makeRoute(approach_m: 400))
        let exit = 20 * p.length_m / 40
        XCTAssertNil(p.state(remaining_m: at(p, exit - 500), confidence: 1))
        XCTAssertNotNil(p.state(remaining_m: at(p, exit - 390), confidence: 1))
    }

    func testNoStageWithoutMomentOrForTurns() throws {
        XCTAssertTrue(LaneStagePlanner(route: try makeRoute(moments: [])).isEmpty)  // corridor alone: count_only or a turn
        let p = LaneStagePlanner(route: try makeRoute())
        XCTAssertNil(p.state(remaining_m: at(p, 30 * p.length_m / 40 - 100), confidence: 1))  // the turn at vertex 30
        XCTAssertTrue(LaneStagePlanner(route: try makeRoute(moments: [2])).isEmpty)  // a moment whose corridor is a turn
    }

    func testMixEasesOverTwoSeconds() {
        var m = LaneStageMix()
        XCTAssertEqual(m.value, 0)
        XCTAssertEqual(m.peek(on: true, dt: 1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(m.value, 0)  // peek does not move
        m.advance(on: true, dt: 0.5)
        XCTAssertEqual(m.value, 0.15625, accuracy: 1e-9)  // smoothstep(0.25): slow start
        m.advance(on: true, dt: 5)
        XCTAssertEqual(m.value, 1)
        m.advance(on: false, dt: 1)
        XCTAssertEqual(m.value, 0.5, accuracy: 1e-9)
        m.advance(on: false, dt: 1)
        XCTAssertEqual(m.value, 0)
        m.advance(on: false, dt: -3)
        XCTAssertEqual(m.value, 0)
    }
}
