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

    /// Two lanes turn right and the next turn sets the left one apart: it is painted to be in, the other faintly.
    func testTheLaneToBeInIsSetApartFromTheOtherTurnLane() throws {
        let r = try route(valid: [false, true, true], tags: ["through", "right", "right"], preferred: [false, true, false])
        let b = try XCTUnwrap(TurnLanes.block(route: r, guide: try XCTUnwrap(TurnLanes.guide(route: r, step: 1)), toStep_m: 100))
        XCTAssertEqual([b.targets.count, b.also.count, b.lanes.count], [1, 1, 1])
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
        XCTAssertNil(TurnLanes.block(route: r, guide: g, toStep_m: 29))
        XCTAssertEqual(try XCTUnwrap(TurnLanes.block(route: r, guide: g, toStep_m: 200)).length_m, 39)
    }

    /// The path leaves the route line 30 m before the lanes (at the car when that is closer), takes its time across into the turn
    /// lane, and the route line is left out from there to where the path rejoins it.
    func testThePathStandsInForTheRouteLine() throws {
        let r = try route(), g = try XCTUnwrap(TurnLanes.guide(route: r, step: 1))
        for toStep in [200.0, 60, 34] {
            let b = try XCTUnwrap(TurnLanes.block(route: r, guide: g, toStep_m: toStep)), cut = try XCTUnwrap(b.cut)
            XCTAssertEqual(cut.index, 1); XCTAssertEqual(cut.after_m, 30, accuracy: 0.5)
            let leaves = min(toStep, g.setback_m + b.length_m + TurnLanes.join_m)
            XCTAssertEqual(cut.before_m, leaves, accuracy: 0.8, "where the line stops at \(toStep)")
            func x(_ p: [Double]) -> Double { (p[0] - Self.lon) / Self.mx }
            func before(_ p: [Double]) -> Double { -(p[1] - Self.lat) / Self.my }
            XCTAssertEqual(x(b.path[0]), 0, accuracy: 0.1)                                  // on the route line
            XCTAssertEqual(before(b.path[0]), cut.before_m, accuracy: 0.6)
            let inLane = try XCTUnwrap(b.path.first { x($0) > 8.9 })
            XCTAssertGreaterThanOrEqual(before(inLane), g.setback_m + TurnLanes.settled_m - 0.6, "across before the stop line at \(toStep)")
            XCTAssertGreaterThanOrEqual(leaves - before(inLane), min(TurnLanes.join_m, toStep - g.setback_m - TurnLanes.settled_m) - 0.6)
            XCTAssertTrue(zip(b.path, b.path.dropFirst()).allSatisfy { before($1) <= before($0) + 0.2 || x($1) > 9.5 }, "never doubles back")
            XCTAssertEqual(x(b.approach.last!), 9, accuracy: 0.1)                           // and ends in the turn lane
        }
        let two = try route(valid: [false, true, true], tags: ["left", "right", "right"]), g2 = try XCTUnwrap(TurnLanes.guide(route: two, step: 1))
        XCTAssertNil(TurnLanes.block(route: two, guide: g2, toStep_m: 200)?.cut)
    }

    /// Whatever the distance the camera closes to, the corner stays between the cards (which reach about 0.46 of the way down the
    /// screen with every row up) and the car.
    func testTheCornerStaysBelowTheCards() {
        let pitch = 60.0, centre = 0.675, f = TurnLanes.focal, c = cos(pitch * .pi / 180), s = sin(pitch * .pi / 180)
        for toStep in stride(from: 20.0, through: 72, by: 1) {
            let d = TurnLanes.cameraDistance(toStep_m: toStep), ahead = TurnLanes.centreAhead_m(share: TurnLanes.drop, distance: d, pitch: pitch)
            func down(_ m: Double) -> Double { let z = m - ahead; return centre - f * z * c / (d + z * s) }  // share of the height from the top
            XCTAssertEqual(down(0), centre + TurnLanes.drop, accuracy: 0.001, "the car at \(toStep)")
            XCTAssertGreaterThan(down(toStep), 0.47, "the corner is under the cards at \(toStep) m")
        }
        XCTAssertEqual(TurnLanes.cameraDistance(toStep_m: 25), TurnLanes.closest_m)
        XCTAssertEqual(TurnLanes.cameraDistance(toStep_m: 250), TurnLanes.widest_m)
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

    /// A sharp turn from the lane on its inside (a ramp off a city street, as at Swift Avenue onto NC 147): the line turns one way, with
    /// no loop back toward the junction.
    func testTheInsideLaneOfASharpTurnDrawsNoLoop() throws {
        var r = try route()
        r.geometry.coordinates = [Self.p(60, 109), Self.p(0, 0), Self.p(-7.6, 11.7), Self.p(-9.6, 14.9), Self.p(-39.6, 29.5), Self.p(-65.7, 44.4)]
        let path = TurnLanes.intoRoad([Self.p(9.4, 32.1), Self.p(-2, 11.6)], route: r, maneuver: 1)
        let ways = zip(path, path.dropFirst()).filter { TurnLanes.meters($0, $1) > 0.05 }
            .map { atan2(($1[0] - $0[0]) / Self.mx, ($1[1] - $0[1]) / Self.my) * 180 / .pi }
        XCTAssertGreaterThan(ways.count, 2)
        for (a, b) in zip(ways, ways.dropFirst()) {  // a right turn: every bend of the line is to the right, or nearly straight
            let bend = (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
            XCTAssertGreaterThan(bend, -25, "bends back at the corner: \(ways.map { Int($0) })")
        }
    }

    /// The map paints violet what the header marks to be in, and draws the way into it.
    func testVioletIsThePreferredLane() throws {
        let r = try route(valid: [false, true, true], tags: ["left", "right", "right"], preferred: [false, false, true])
        let b = try XCTUnwrap(TurnLanes.block(route: r, guide: try XCTUnwrap(TurnLanes.guide(route: r, step: 1)), toStep_m: 200))
        XCTAssertEqual([b.targets.count, b.also.count], [1, 1])
        XCTAssertFalse(b.path.isEmpty)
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
