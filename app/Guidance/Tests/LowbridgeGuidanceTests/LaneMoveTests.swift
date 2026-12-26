import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class LaneMoveTests: XCTestCase {
    func moment(targets: [Int], count: Int, side: String = "right") throws -> LaneMoment {
        let json = """
        {"maneuver_index":1,"kind":"exit","location":{"lat":35.9,"lon":-78.9},"road":"","exit_ref":"4A","lane_count":\(count),
         "target_lanes":\(targets),"side":"\(side)","start_before_m":805,"chained_to_previous":false,"phrase":"right lane from 0.5 mi"}
        """
        return try JSONDecoder().decode(LaneMoment.self, from: Data(json.utf8))
    }

    func testMoveOnlyWithAKnownLaneOutsideTheTargets() throws {
        let m = try moment(targets: [2], count: 3)
        XCTAssertNil(LaneMove.lanes(current: nil, laneCount: 3, moment: m))
        XCTAssertNil(LaneMove.lanes(current: 2, laneCount: 3, moment: m))
        XCTAssertEqual(LaneMove.lanes(current: 0, laneCount: 3, moment: m), 2)
        XCTAssertEqual(LaneMove.phrase(2), "Move 2 lanes right")
        XCTAssertEqual(LaneMove.phrase(-1), "Move 1 lane left")
        // more lanes here than at the junction: which side ends is unknown, so no hint
        XCTAssertNil(LaneMove.lanes(current: 1, laneCount: 4, moment: m))
        // a lane on the left that has not started yet: the numbering is off, so no hint
        XCTAssertNil(LaneMove.lanes(current: 1, laneCount: 2, moment: try moment(targets: [0], count: 3, side: "left")))
    }

    /// An exit lane that starts 200 m ahead, 5 m right of a route running north: the path follows the route, then moves across.
    func testLeadRunsAlongTheRouteIntoTheLane() throws {
        let k = cos(35.9 * .pi / 180) * 111_195
        func p(_ x: Double, _ y: Double) -> [Double] { [-78.9 + x / k, 35.9 + y / 111_195] }
        let lane = { (i: Int, branch: String, target: Bool, x: Double, from: Double, to: Double) in
            "{\"branch\":\"\(branch)\",\"index\":\(i),\"target\":\(target),\"polygon\":[],\"centerline\":[" +
                stride(from: from, through: to, by: 10).map { "[\(p(x, $0)[0]),\(p(x, $0)[1])]" }.joined(separator: ",") + "]}"
        }
        func corridor(_ lanes: [String]) throws -> LaneCorridor {
            let json = "{\"maneuver_index\":1,\"kind\":\"exit\",\"level\":\"full\",\"lane_width_m\":3.6,\"approach_m\":400,\"after_m\":100,\"target_lanes\":[2],\"lanes\":["
                + lanes.joined(separator: ",") + "],\"markings\":[],\"arrows\":[],\"osm_way_ids\":[]}"
            return try JSONDecoder().decode(LaneCorridor.self, from: Data(json.utf8))
        }
        let route = [p(0, 0), p(0, 300), p(0, 400)]
        let c = try corridor([lane(2, "approach", true, 5, 200, 300), lane(0, "route", true, 5, 300, 390)])
        func metres(_ g: GeoPoint) -> (x: Double, y: Double) { ((g.longitude + 78.9) * k, (g.latitude - 35.9) * 111_195) }
        let far = LaneMove.lead(corridor: c, route: route, from: GeoPoint(latitude: p(0, 20)[1], longitude: p(0, 20)[0]))
        XCTAssertEqual(metres(far[0]).y, 0, accuracy: 0.5, "behind the car")
        XCTAssertTrue(far.filter { metres($0).y <= 159 }.allSatisfy { abs(metres($0).x) < 0.1 }, "on the route until it turns across")
        XCTAssertEqual(metres(far.last!).x, 5, accuracy: 0.2); XCTAssertEqual(metres(far.last!).y, 200, accuracy: 0.5)
        let alongside = LaneMove.lead(corridor: c, route: route, from: GeoPoint(latitude: p(0, 250)[1], longitude: p(0, 250)[0]))
        XCTAssertEqual(metres(alongside[0]).y, 220, accuracy: 0.5)
        XCTAssertEqual(metres(alongside.last!).x, 5, accuracy: 0.2); XCTAssertEqual(metres(alongside.last!).y, 290, accuracy: 0.5)
        let two = try corridor([lane(1, "approach", true, 1, 0, 300), lane(2, "approach", true, 5, 0, 300)])
        XCTAssertTrue(LaneMove.lead(corridor: two, route: route, from: GeoPoint(latitude: p(0, 20)[1], longitude: p(0, 20)[0])).isEmpty)
        XCTAssertTrue(LaneMove.lead(corridor: c, route: route, from: GeoPoint(latitude: p(0, 395)[1], longitude: p(0, 395)[0])).isEmpty)
        // a route that starts near the car's place and wanders far off before coming to it
        let around = [p(-100, 0), p(-100, -10), p(-1000, -10), p(-1000, -400), p(0, -400), p(0, 0), p(0, 300), p(0, 400)]
        let later = LaneMove.lead(corridor: c, route: around, from: GeoPoint(latitude: p(0, 20)[1], longitude: p(0, 20)[0]))
        XCTAssertEqual(metres(try XCTUnwrap(later.last)).y, 200, accuracy: 0.5)
    }

    func testPathStartsAtTheCarAndMovesSideways() throws {
        // two straight lanes heading north, about 3.6 m apart; the target is the right one
        let lane = { (i: Int, lon: Double) in
            "{\"branch\":\"approach\",\"index\":\(i),\"target\":\(i == 1),\"polygon\":[],\"centerline\":[" +
                (0...10).map { "[\(lon),\(35.9 + Double($0) * 0.0001)]" }.joined(separator: ",") + "]}"
        }
        let json = """
        {"maneuver_index":1,"kind":"exit","level":"full","lane_width_m":3.6,"approach_m":100,"after_m":0,"target_lanes":[1],
         "lanes":[\(lane(0, -78.90000)),\(lane(1, -78.89996))],"markings":[],"arrows":[],"osm_way_ids":[]}
        """
        let c = try JSONDecoder().decode(LaneCorridor.self, from: Data(json.utf8))
        let car = GeoPoint(latitude: 35.9001, longitude: -78.90000)
        let p = LaneMove.path(corridor: c, from: car, move: 1, current: 0)
        XCTAssertEqual(p.count, 25)
        XCTAssertEqual(p.first!.latitude, car.latitude, accuracy: 1e-7)
        XCTAssertEqual(p.last!.longitude, -78.89996, accuracy: 1e-7)
        XCTAssertGreaterThan(RouteTracker.meters(car, p.last!), 50)
        XCTAssertTrue(LaneMove.path(corridor: c, from: GeoPoint(latitude: 36, longitude: -79), move: 1, current: 0).isEmpty)
    }

    /// Exit 4A's neighbour in the fixtures: a merge lane (ends 405 m before the exit) and the exit lane (starts 330 m
    /// before it) both carry lane number 2. Only the second may be highlighted or pointed at.
    func testTheEndingMergeLaneIsNeverATarget() throws {
        for name in ["lb091-nc147-exit3", "lb091-nc147-exit4a"] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).route.json")
            let data = try Data(contentsOf: url)
            let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let routeData = try JSONSerialization.data(withJSONObject: (json["routes"] as? [Any])?.first ?? json["route"] ?? json)
            let route = try JSONDecoder().decode(Route.self, from: routeData)
            let c = try XCTUnwrap(route.lane_corridors?.first { $0.kind == "exit" })
            let marked = c.lanes.filter { $0.target && $0.branch == "approach" }
            XCTAssertEqual(marked.count, 2, name)
            let leading = marked.filter { LaneMove.leadsToManeuver($0, in: c) }
            XCTAssertEqual(leading.count, 1, name)
            // alongside the merge lane (its middle) there is nothing to move into
            let merge = try XCTUnwrap(marked.first { !LaneMove.leadsToManeuver($0, in: c) })
            let mid = merge.centerline[merge.centerline.count / 2]
            XCTAssertTrue(LaneMove.path(corridor: c, from: GeoPoint(latitude: mid[1], longitude: mid[0]), move: 1, current: 1).isEmpty, name)
        }
    }

    /// The hint comes as soon as the map says the exit lane exists, not at a fixed distance: about 330 m before exit 3 and
    /// 100 m before exit 4A. Before that there is no lane to move into.
    func testThePathAppearsWhereTheExitLaneStarts() throws {
        for (name, shows, hidden) in [("lb091-nc147-exit3", [300.0, 200, 80], [500.0, 380]), ("lb091-nc147-exit4a", [90.0, 60], [400.0, 200, 130])] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).route.json")
            let route = try JSONDecoder().decode(Route.self, from: try Data(contentsOf: url))
            let c = try XCTUnwrap(route.lane_corridors?.first { $0.kind == "exit" })
            let line = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
            func car(_ before_m: Double) -> GeoPoint {
                var i = route.maneuvers[c.maneuver_index].geometry_index, left = before_m
                while left > RouteTracker.meters(line[i - 1], line[i]) { left -= RouteTracker.meters(line[i - 1], line[i]); i -= 1 }
                let a = line[i], b = line[i - 1], t = left / RouteTracker.meters(a, b)
                return GeoPoint(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t)
            }
            for d in shows { XCTAssertFalse(LaneMove.path(corridor: c, from: car(d), move: 1, current: 1).isEmpty, "\(name) \(d)") }
            for d in hidden { XCTAssertTrue(LaneMove.path(corridor: c, from: car(d), move: 1, current: 1).isEmpty, "\(name) \(d)") }
        }
    }
}
