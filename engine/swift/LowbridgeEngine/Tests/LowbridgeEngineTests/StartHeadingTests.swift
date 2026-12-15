import XCTest
@testable import LowbridgeEngine

/// LB-034: a start heading keeps a reroute from opening with a U-turn.
final class StartHeadingTests: XCTestCase {
    func engine(_ f: Fixture) throws -> Engine { let p = tmpPath("heading"); try f.write(p); return try Engine(graphPath: p) }
    // Driver on Row 1 (nodes 3-4-5), 80% of the way from node 3 to node 4, heading east. Destination: node 0 (south-west corner of the grid).
    func request(_ heading: Double?) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.991, lon: -78.8992), destination: Coordinate(lat: 35.99, lon: -78.90))
        r.start_heading_deg = heading
        r.options = RouteOptions(intersection_costs: false)  // exact speed-limit times (#198)
        return r
    }

    func testMissedTurnContinuesForward() throws {
        let e = try engine(grid())
        let plain = try XCTUnwrap(e.route(request(nil)).route)
        XCTAssertLessThan(plain.geometry.coordinates[1][0], plain.geometry.coordinates[0][0])  // no heading: turns around at once
        let fwd = try XCTUnwrap(e.route(request(90)).route)
        XCTAssertGreaterThan(fwd.geometry.coordinates[1][0], fwd.geometry.coordinates[0][0])  // heading east: on to the next junction
        XCTAssertEqual(fwd.maneuvers.first?.bearing_after_deg ?? 0, 90, accuracy: 1)
        // The penalty is not part of the reported time: 0.2 + 1 + 1 blocks of 10 s.
        XCTAssertEqual(fwd.duration_s, 22, accuracy: 0.1)
        XCTAssertEqual(plain.duration_s, 18, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(e.route(request(270)).route).duration_s, 18, accuracy: 0.1)  // heading west: no penalty on the best route
        XCTAssertEqual(try XCTUnwrap(e.route(request(0)).route).geometry.coordinates[1][0], plain.geometry.coordinates[1][0])  // exactly 90 degrees off both ways: neither is against
    }

    func testUTurnWhenNothingElseReaches() throws {
        var f = Fixture()  // the road ahead leaves over a one-way edge, and turning round at its junction is banned
        f.nodes = [(35.99, -78.90), (35.99, -78.899), (35.99, -78.898)]
        f.road(0, 1, 10_000, name: "Two Way")
        f.edge(1, 2, 10_000, name: "One Way")
        f.restrictions = [[0, 1]]  // no U-turn at the junction ahead (edge 0 east, edge 1 its twin)
        let r = try engine(f).route(request(90))
        XCTAssertEqual(r.status, "ok")
        XCTAssertEqual(r.route?.duration_s ?? 0, 8, accuracy: 0.1)  // the U-turn, at its real cost
    }

    func testHeadingRange() throws {
        XCTAssertEqual(try engine(grid()).route(request(400)).error?.code, "invalid_request")
        XCTAssertEqual(try engine(grid()).route(request(-1)).error?.code, "invalid_request")
    }
}
