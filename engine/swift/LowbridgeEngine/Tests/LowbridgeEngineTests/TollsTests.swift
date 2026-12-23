import XCTest
@testable import LowbridgeEngine

/// NAV-12: route.tolls lists the toll stretches of a route; `[]` segments mean toll-free (nil would mean an engine older than 1.13).
final class TollsTests: XCTestCase {
    func engine(flags: UInt16, detour: Bool = true) throws -> Engine {
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.945, -78.90), (35.90, -78.899), (35.945, -78.899)]
        f.edge(2, 3, 100_000, name: "Fast Road", flags: flags, roadClass: 6)
        if detour { f.road(0, 1, 300_000, name: "Slow Road"); f.road(2, 0, 1_000); f.road(3, 1, 1_000) }
        let p = tmpPath("tolls"); try f.write(p); return try Engine(graphPath: p)
    }
    func request(avoid: Bool = false) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.90, lon: -78.899), destination: Coordinate(lat: 35.945, lon: -78.899))
        r.options = RouteOptions(avoid_tolls: avoid); return r
    }

    func testTollRoadIsListedWithNameAndLength() throws {
        let route = try XCTUnwrap(try engine(flags: EdgeFlag.toll).route(request()).route)
        let t = try XCTUnwrap(route.tolls)
        XCTAssertTrue(t.has_toll)
        XCTAssertEqual(t.segments.count, 1)
        XCTAssertEqual(t.segments[0].name, "Fast Road")
        XCTAssertEqual(t.segments[0].from_m, 0, accuracy: 0.1)
        XCTAssertEqual(t.segments[0].length_m, route.distance_m, accuracy: 1)  // the whole route is the toll road
        XCTAssertEqual(t.length_m, t.segments[0].length_m, accuracy: 0.1)
    }

    func testTollFreeRouteHasEmptyListNotNil() throws {
        let t = try XCTUnwrap(try engine(flags: 0).route(request()).route?.tolls)
        XCTAssertFalse(t.has_toll); XCTAssertTrue(t.segments.isEmpty)
    }

    func testAvoidingMovesTheRouteOffTheToll() throws {
        let e = try engine(flags: EdgeFlag.toll)
        XCTAssertTrue(try XCTUnwrap(e.route(request()).route?.tolls).has_toll)
        XCTAssertFalse(try XCTUnwrap(e.route(request(avoid: true)).route?.tolls).has_toll)
        // No way round: the route keeps the toll and says so (toll_not_avoided).
        let r = try XCTUnwrap(try engine(flags: EdgeFlag.toll, detour: false).route(request(avoid: true)).route)
        XCTAssertTrue(try XCTUnwrap(r.tolls).has_toll)
        XCTAssertEqual(r.warnings.map { $0.code }, ["toll_not_avoided"])
    }
}
