import XCTest
@testable import LowbridgeEngine

/// LB-051: stops between origin and destination, routed in order.
final class WaypointTests: XCTestCase {
    func engine() throws -> Engine { let p = tmpPath("waypoints"); try grid().write(p); return try Engine(graphPath: p) }
    // Grid nodes: 0 south-west (35.990, -78.900), 6 north-west, 2 south-east. Direct 0 -> 2 is 20 s; via 6 is 20 + 40 s.
    let a = Coordinate(lat: 35.990, lon: -78.900), stop = Coordinate(lat: 35.992, lon: -78.900, name: "Duke Chapel"), b = Coordinate(lat: 35.990, lon: -78.898)

    func testRoutesThroughStopInOrder() throws {
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [stop]
        let r = try XCTUnwrap(try engine().route(req).route)
        XCTAssertEqual(r.duration_s, 60, accuracy: 0.1)
        XCTAssertEqual(r.legs?.map { $0.duration_s }, [20, 40])
        XCTAssertEqual(r.legs?.map { $0.distance_m }.reduce(0, +) ?? 0, r.distance_m, accuracy: 0.2)
        let i = try XCTUnwrap(r.legs?[0].arrive_maneuver_index)
        XCTAssertEqual(r.maneuvers[i].type, "arrive_waypoint")
        XCTAssertEqual(r.maneuvers[i].instruction, "You have arrived at stop 1, Duke Chapel")
        XCTAssertEqual(r.maneuvers.last?.type, "arrive")
        XCTAssertEqual(r.legs?[1].arrive_maneuver_index, r.maneuvers.count - 1)
        // The stop is on the line, at the arrive_waypoint's geometry index; the line is one piece.
        let at = r.geometry.coordinates[r.maneuvers[i].geometry_index]
        XCTAssertEqual(at[1], 35.992, accuracy: 1e-6)
        XCTAssertEqual(r.maneuvers[i + 1].type, "depart")
        XCTAssertEqual(r.maneuvers[i + 1].geometry_index, r.maneuvers[i].geometry_index)
        XCTAssertEqual(r.snapped_origin.lat, 35.990, accuracy: 1e-6)
        XCTAssertEqual(r.snapped_destination.lon, -78.898, accuracy: 1e-6)
        XCTAssertEqual(r.geometry.coordinates.count, r.maneuvers.last!.geometry_index + 1)
    }

    func testNoWaypointsIsUnchanged() throws {
        let e = try engine()
        let plain = e.route(RouteRequest(origin: a, destination: b))
        var empty = RouteRequest(origin: a, destination: b)
        empty.waypoints = []
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        XCTAssertEqual(try enc.encode(e.route(empty).route), try enc.encode(plain.route))
        XCTAssertNil(plain.route?.legs)
        let json = String(decoding: e.route(json: Data(#"{"origin":{"lat":35.99,"lon":-78.9},"destination":{"lat":35.99,"lon":-78.898}}"#.utf8)), as: UTF8.self)
        XCTAssertFalse(json.contains("legs"))
    }

    func testThreeLegsNumberTheStops() throws {
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [stop, Coordinate(lat: 35.992, lon: -78.898)]
        let r = try XCTUnwrap(try engine().route(req).route)
        XCTAssertEqual(r.legs?.count, 3)
        XCTAssertEqual(r.maneuvers.filter { $0.type == "arrive_waypoint" }.map { $0.instruction },
                       ["You have arrived at stop 1, Duke Chapel", "You have arrived at stop 2"])
    }

    func testStartHeadingOnlyFirstLegAndOptionsKept() throws {
        var req = RouteRequest(origin: Coordinate(lat: 35.991, lon: -78.8992), destination: Coordinate(lat: 35.99, lon: -78.90))
        req.waypoints = [Coordinate(lat: 35.991, lon: -78.898)]
        req.start_heading_deg = 90
        let r = try XCTUnwrap(try engine().route(req).route)
        XCTAssertGreaterThan(r.geometry.coordinates[1][0], r.geometry.coordinates[0][0])  // leg 1 continues east, as in StartHeadingTests
        XCTAssertEqual(r.legs?.count, 2)
    }

    /// Every leg honours the avoid options: Row 0 (south edge of the grid) is a toll road, so each leg goes round it.
    func testLegsHonourAvoidOptions() throws {
        var f = grid()
        for i in f.edges.indices where f.edges[i].name == "Row 0" { f.edges[i].flags = EdgeFlag.toll }
        let p = tmpPath("waypoints-avoid"); try f.write(p)
        let e = try Engine(graphPath: p)
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [Coordinate(lat: 35.990, lon: -78.899)]  // node 1, on the toll row: 10 s + 10 s on the toll road
        XCTAssertEqual(try XCTUnwrap(e.route(req).route).duration_s, 20, accuracy: 0.1)
        req.options = RouteOptions(avoid_tolls: true)
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertGreaterThan(r.duration_s, 20)  // each leg left the toll row for the next one up
        XCTAssertEqual(r.legs?.count, 2)
    }

    func testErrors() throws {
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [Coordinate(lat: 40, lon: -78.9)]  // far from any road
        let e = try XCTUnwrap(try engine().route(req).error)
        XCTAssertEqual(e.code, "no_road_nearby")
        XCTAssertTrue(e.message.hasPrefix("leg 1:"), e.message)
        req.waypoints = Array(repeating: stop, count: 21)
        XCTAssertEqual(try engine().route(req).error?.code, "invalid_request")
        req.waypoints = [Coordinate(lat: 95, lon: 0)]
        XCTAssertEqual(try engine().route(req).error?.code, "invalid_request")
    }
}
