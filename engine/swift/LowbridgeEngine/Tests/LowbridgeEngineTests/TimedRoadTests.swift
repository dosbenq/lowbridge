import XCTest
@testable import LowbridgeEngine

/// Roads whose direction or access changes by the hour are kept off, with the reason, until the engine can follow the hours.
final class TimedRoadTests: XCTestCase {
    // Express road 2 -> 3 (100 s, way 7) next to a slow way round 2 -> 0 -> 1 -> 3 (302 s); `detour: false` removes it.
    func engine(detour: Bool = true, kind: TimedRoads.Kind = .reversible, slow_ms: UInt32 = 300_000) throws -> Engine {
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.945, -78.90), (35.90, -78.899), (35.945, -78.899)]
        f.edge(2, 3, 100_000, name: "Express Lanes")
        f.edges[0].way = 7
        f.road(2, 0, 1_000); f.road(3, 1, 1_000)
        if detour { f.road(0, 1, slow_ms, name: "Slow Road") }
        let p = tmpPath("timed"); try f.write(p)
        let e = try Engine(graphPath: p, intersectionParams: .atTheLimit)
        e.timedRoads = [7: kind]
        return e
    }
    // The ends sit on the short links, so neither is on the timed road itself.
    let trip = RouteRequest(origin: Coordinate(lat: 35.90, lon: -78.8995), destination: Coordinate(lat: 35.945, lon: -78.8995))

    func testKeepsOffTheTimedRoadAndSaysWhy() throws {
        let r = try XCTUnwrap(engine().route(trip).route)
        XCTAssertGreaterThan(r.duration_s, 290)
        XCTAssertEqual(r.warnings.map { $0.code }, ["timed_road_avoided"])
        XCTAssertEqual(r.warnings[0].message, "Avoids Express Lanes: its direction changes by time of day")
        XCTAssertEqual(r.warnings[0].osm_way_id, 7)
    }

    func testReasonFollowsTheKind() throws {
        for kind in [TimedRoads.Kind.hourlyOneWay, .closedAtTimes] {
            let r = try XCTUnwrap(engine(kind: kind).route(trip).route)
            XCTAssertEqual(r.warnings.map { $0.message }, ["Avoids Express Lanes: \(kind.reason)"])
        }
    }

    func testUsesItWhenThereIsNoOtherWayAndSaysWhatToCheck() throws {
        let r = try XCTUnwrap(engine(detour: false).route(trip).route)
        XCTAssertEqual(r.warnings.map { $0.code }, ["timed_road_used"])
        XCTAssertTrue(r.warnings[0].message.contains("Express Lanes"))
        XCTAssertTrue(r.warnings[0].message.contains("check the signs"))
        XCTAssertFalse(r.warnings[0].message.lowercased().contains("safe"))
    }

    func testATripThatStartsOnTheTimedRoadIsNotMovedOffIt() throws {
        let r = try XCTUnwrap(engine().route(RouteRequest(origin: Coordinate(lat: 35.91, lon: -78.899), destination: Coordinate(lat: 35.945, lon: -78.8995))).route)
        XCTAssertLessThan(r.duration_s, 110)
        XCTAssertEqual(r.warnings.map { $0.code }, ["timed_road_used"])
    }

    // Starting on an express road with no exit before its next piece: that piece opens, and another timed road later stays closed.
    func testAStartThatNeedsOneMorePieceDoesNotOpenEveryTimedRoad() throws {
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.91, -78.90), (35.92, -78.90), (35.93, -78.90), (35.93, -78.899), (37.10, -78.899)]
        f.edge(0, 1, 60_000, name: "Express Lanes"); f.edges[0].way = 7
        f.edge(1, 2, 60_000, name: "Express Lanes"); f.edges[1].way = 8
        f.edge(2, 3, 60_000, name: "Bridge Lanes"); f.edges[2].way = 9
        f.road(2, 4, 200_000, name: "Slow Road"); f.road(4, 3, 200_000, name: "Slow Road")
        f.road(4, 5, 9_000_000, name: "Long Road")  // over 80 km: the area past the exit is not closed in
        let p = tmpPath("timed-end"); try f.write(p)
        let e = try Engine(graphPath: p, intersectionParams: .atTheLimit)
        e.timedRoads = [7: .reversible, 8: .reversible, 9: .reversible]
        let r = try XCTUnwrap(e.route(RouteRequest(origin: Coordinate(lat: 35.905, lon: -78.90), destination: Coordinate(lat: 35.93, lon: -78.8995))).route)
        XCTAssertGreaterThan(r.duration_s, 350)  // round by the slow road, not over the bridge lanes
        XCTAssertFalse(r.warnings.contains { $0.code == "timed_road_avoided" && $0.message.contains("Express Lanes") })  // used, so not "avoided" too
        XCTAssertEqual(Set(r.warnings.map { $0.code }), ["timed_road_used", "timed_road_avoided"])
        XCTAssertEqual(r.warnings.filter { $0.code == "timed_road_avoided" }.map { $0.osm_way_id }, [9])
    }

    func testAWayRoundOfMoreThanTwentyMinutesIsNotTaken() throws {
        let r = try XCTUnwrap(engine(slow_ms: 1_500_000).route(trip).route)  // 25 min round against under 2 on the express road
        XCTAssertLessThan(r.duration_s, 110)
        XCTAssertEqual(r.warnings.map { $0.code }, ["timed_road_used"])
    }

    // A truck goes far round for a low bridge anyway. Opening a timed road that costs seconds to avoid would gain nothing.
    func testALongWayRoundForTheTruckOpensNothing() throws {
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.92, -78.90), (35.94, -78.90), (35.90, -78.899), (35.92, -78.899), (35.94, -78.899)]
        f.attrs.append(attrRecord(height: 300))
        f.edge(0, 1, 50_000, name: "Express Lanes"); f.edges[0].way = 7
        let bridge = f.edge(1, 2, 50_000, name: "Low Bridge", flags: 0x100); f.edges[bridge].attr = 1; f.edges[bridge].way = 8
        f.road(0, 3, 1_000); f.road(3, 4, 60_000, name: "Side Street"); f.road(4, 1, 1_000)
        f.road(1, 5, 1_500_000, name: "Long Way"); f.road(5, 2, 1_000)
        let p = tmpPath("timed-truck"); try f.write(p)
        let e = try Engine(graphPath: p, intersectionParams: .atTheLimit)
        e.timedRoads = [7: .reversible]
        var req = RouteRequest(origin: Coordinate(lat: 35.90, lon: -78.8995), destination: Coordinate(lat: 35.94, lon: -78.8995))
        req.vehicle = Vehicle(height_m: 4, weight_kg: 20000, hgv: true)
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertGreaterThan(r.duration_s, 1_400)  // the long way: the bridge is closed to this truck
        XCTAssertFalse(r.warnings.contains { $0.code == "timed_road_used" })
        XCTAssertTrue(r.warnings.contains { $0.code == "timed_road_avoided" && $0.osm_way_id == 7 })
    }

    func testAListWithoutTheRoadChangesNothing() throws {
        let e = try engine(); e.timedRoads = [99: .reversible]
        let r = try XCTUnwrap(e.route(trip).route)
        XCTAssertLessThan(r.duration_s, 110)
        XCTAssertTrue(r.warnings.isEmpty)
    }

    func testListParsing() {
        XCTAssertEqual(TimedRoads.parse("# comment\n12 r\n13 o\n14 c\nbad line\n"), [12: .reversible, 13: .hourlyOneWay, 14: .closedAtTimes])
    }
}
