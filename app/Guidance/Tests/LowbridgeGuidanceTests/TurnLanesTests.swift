import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// A made-up right turn: north up a road for 200 m, then east. Three lanes reach the stop line 15 m short of the junction, the right one
/// for the turn.
final class TurnLanesTests: XCTestCase {
    static let lat = 36.0, lon = -78.9
    static var mx: Double { 1 / (cos(lat * .pi / 180) * 111_195) }
    static let my = 1.0 / 111_195
    static func p(_ x: Double, _ y: Double) -> [Double] { [lon + x * mx, lat + y * my] }

    private func route(valid: [Bool] = [false, false, true], tags: [String] = ["left", "through", "right"], level: String = "full",
                       kind: String = "turn", modifier: String = "right", laneCount: Int = 3, approach: Double = 115, preferred: [Bool]? = nil) throws -> Route {
        func json(_ v: Any) -> String { String(data: try! JSONSerialization.data(withJSONObject: v), encoding: .utf8)! }
        let best = preferred ?? valid
        let lanes = tags.indices.map { "{\"indications\":\(json(tags[$0].split(separator: ";").map(String.init))),\"valid\":\(valid[$0]),\"preferred\":\(best[$0]),\"active_indication\":null}" }
        let geo = [Self.p(0, -200), Self.p(0, 0), Self.p(200, 0)]
        func maneuver(_ type: String, _ mod: String, _ i: Int, _ extra: String) -> String {
            "{\"type\":\"\(type)\",\"modifier\":\"\(mod)\",\"location\":{\"lat\":\(geo[i][1]),\"lon\":\(geo[i][0])},\"geometry_index\":\(i),\"bearing_before_deg\":0,\"bearing_after_deg\":90,"
                + "\"distance_m\":200,\"duration_s\":20,\"street_name\":\"\",\"ref\":\"\",\"destination\":\"\",\"destination_ref\":\"\",\"exit_ref\":\"\",\"instruction\":\"\",\"road\":\"\",\"distance_before_m\":200,\"lane_guidance\":\(extra)}"
        }
        let centre = (0..<laneCount).map { i -> [String: Any] in
            let x = 1.8 + Double(i) * 3.6
            return ["branch": "approach", "index": i, "target": best[min(i, best.count - 1)], "centerline": [Self.p(x, -115), Self.p(x, -15)], "polygon": [[Double]]()]
        }
        let corridor: [String: Any] = ["maneuver_index": 1, "kind": kind, "level": level, "lane_width_m": 3.6, "approach_m": approach, "after_m": 0, "target_lanes": [2],
            "lanes": centre, "osm_way_ids": [1], "arrows": [[String: Any]](),
            "markings": [["type": "stop_line", "style": "solid", "color": "white", "line": [Self.p(0, -15), Self.p(10.8, -15)]],
                         ["type": "edge", "style": "solid", "color": "white", "line": [Self.p(10.8, -115), Self.p(10.8, -15)]]]]
        let text = "{\"distance_m\":400,\"duration_s\":40,\"snapped_origin\":{\"lat\":36,\"lon\":-78.9},\"snapped_destination\":{\"lat\":36,\"lon\":-78.9},\"geometry\":{\"type\":\"LineString\",\"coordinates\":\(json(geo))},\"maneuvers\":["
            + maneuver("depart", "straight", 0, "null") + "," + maneuver("turn", modifier, 1, "{\"lanes\":[\(lanes.joined(separator: ","))],\"starts_at_m\":100,\"source\":\"osm_turn_lanes\"}")
            + "],\"warnings\":[],\"lane_corridors\":[\(json(corridor))]}"
        return try JSONDecoder().decode(Route.self, from: Data(text.utf8))
    }

    func testGoodDataIsDrawn() throws {
        let g = try XCTUnwrap(TurnLanes.guide(route: route(), step: 1))
        XCTAssertEqual(g.setback_m, 15, accuracy: 0.5)
    }

    func testAnythingDoubtfulIsNotDrawn() throws {
        XCTAssertNil(TurnLanes.guide(route: try route(level: "count_only"), step: 1))
        XCTAssertNil(TurnLanes.guide(route: try route(kind: "exit"), step: 1))           // the freeway stage has its own rule
        XCTAssertNil(TurnLanes.guide(route: try route(modifier: "slight_right"), step: 1))
        XCTAssertNil(TurnLanes.guide(route: try route(valid: [true, true, true]), step: 1))   // nothing to choose
        XCTAssertNil(TurnLanes.guide(route: try route(tags: ["left", "through", "through"]), step: 1))  // the tags do not say right
        XCTAssertNil(TurnLanes.guide(route: try route(laneCount: 2), step: 1))           // a lane missing from the corridor
        XCTAssertNil(TurnLanes.guide(route: try route(approach: 20), step: 1))
        XCTAssertNil(TurnLanes.guide(route: try route(), step: 0))
    }

    /// The stretch is always ahead of the car, and gone before the car would be on it.
    func testNothingIsPaintedUnderTheCar() throws {
        let r = try route(), g = try XCTUnwrap(TurnLanes.guide(route: r, step: 1))
        for toStep in stride(from: 250.0, through: 0, by: -1) {
            guard let b = TurnLanes.block(route: r, guide: g, toStep_m: toStep) else { continue }
            XCTAssertLessThanOrEqual(b.length_m, TurnLanes.block_m)
            let nearest = (b.lanes + b.targets).map { -($0[0][1] - Self.lat) / Self.my }.max()!  // metres before the junction
            XCTAssertLessThanOrEqual(nearest, toStep - TurnLanes.ahead_m + 0.6, "under the car at \(toStep)")
        }
        XCTAssertNil(TurnLanes.block(route: r, guide: g, toStep_m: 30))
        XCTAssertEqual(try XCTUnwrap(TurnLanes.block(route: r, guide: g, toStep_m: 200)).length_m, 39)
    }

    func testOneLaneGetsThePathRoundTheCorner() throws {
        let r = try route(), g = try XCTUnwrap(TurnLanes.guide(route: r, step: 1))
        let b = try XCTUnwrap(TurnLanes.block(route: r, guide: g, toStep_m: 200))
        XCTAssertEqual(b.targets.count, 1); XCTAssertEqual(b.lanes.count, 2)
        let end = try XCTUnwrap(b.path.last)
        XCTAssertEqual((end[0] - Self.lon) / Self.mx, 30, accuracy: 1)   // 30 m along the road taken
        XCTAssertEqual((end[1] - Self.lat) / Self.my, 0, accuracy: 1)
        let two = try route(valid: [false, true, true], tags: ["left", "right", "right"]), g2 = try XCTUnwrap(TurnLanes.guide(route: two, step: 1))
        XCTAssertEqual(TurnLanes.block(route: two, guide: g2, toStep_m: 200)?.path, [])
    }

    /// The map paints the lanes the header marks, even where the corridor prefers one of them.
    func testVioletLanesAreTheUsableOnes() throws {
        let r = try route(valid: [false, true, true], tags: ["left", "right", "right"], preferred: [false, false, true])
        let g = try XCTUnwrap(TurnLanes.guide(route: r, step: 1))
        XCTAssertEqual(try XCTUnwrap(TurnLanes.block(route: r, guide: g, toStep_m: 200)).targets.count, 2)
    }

    func testACrosswalkCountsOnlyWhenTheRouteRunsOverIt() throws {
        let path = Crosswalk.path(route: try route(), step: 1)
        XCTAssertTrue(Crosswalk.onPath([[Self.p(10, -8), Self.p(10, 8)]], path: path))     // across the road taken
        XCTAssertFalse(Crosswalk.onPath([[Self.p(10, 5), Self.p(40, 5)]], path: path))     // beside it
        XCTAssertFalse(Crosswalk.onPath([[Self.p(80, -8), Self.p(80, 8)]], path: path))    // farther than the turn
    }
}

final class RoadShieldTests: XCTestCase {
    func testTheThreeFamilies() {
        XCTAssertEqual(RoadShield.from(ref: "I 40;I 85", destinationRef: "", country: "US"), [RoadShield(.interstate, "40"), RoadShield(.interstate, "85")])
        XCTAssertEqual(RoadShield.from(ref: "NC 147", destinationRef: "", country: "US"), [RoadShield(.state, "147")])
        XCTAssertEqual(RoadShield.from(ref: "", destinationRef: "US 70 East", country: "US"), [RoadShield(.us, "70")])
    }

    func testNoShieldWhereItWouldNameAnotherRoad() {
        XCTAssertEqual(RoadShield.from(ref: "US 15 Business;US 501 Business", destinationRef: "", country: "US"), [])
        XCTAssertEqual(RoadShield.from(ref: "SR 1308", destinationRef: "", country: "US"), [])
        XCTAssertEqual(RoadShield.from(ref: "ON 401", destinationRef: "", country: "CA"), [])
        XCTAssertEqual(RoadShield.from(ref: "", destinationRef: "", country: "US"), [])
    }
}
