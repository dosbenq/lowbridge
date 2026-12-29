import Foundation
import XCTest
@testable import LowbridgeEngine
@testable import LowbridgeHorizon

/// "Prefer my usual roads" (`options.usual`, docs/interfaces/usual-ways.md), on the committed Durham graph: a habit is made by
/// "driving" one of the alternative routes of a trip five times, as the app would record it.
final class UsualWaysTests: XCTestCase {
    let engine = CancelTests.engine

    /// A trip whose second route is about two minutes slower than the fastest.
    func trip(_ options: RouteOptions? = nil) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 36.04363, lon: -78.84937), destination: Coordinate(lat: 35.95928, lon: -78.87803))
        r.departure_time = "2026-12-16T15:00:00Z"
        r.options = options
        return r
    }

    func habit(_ edges: [Int], drives: Int = 5) -> [String: String] {
        var h = DrivingHistory()
        for _ in 0..<drives {
            for (a, b) in zip(edges, edges.dropFirst()) { if let c = engine.graph.junctionChoice(from: a, to: b) { h.record(c) } }
        }
        return h.usualWays()
    }

    func routes() throws -> (fast: Route, other: Route) {
        var o = RouteOptions(); o.alternatives = 3
        let r = try XCTUnwrap(engine.route(trip(o)).routes)
        return (r[0], r[1])
    }

    func bytes(_ r: RouteResponse) -> Data {
        var r = r; r.meta.compute_ms = 0
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return try! enc.encode(r)
    }

    func options(_ ways: [String: String]) -> RouteOptions { var o = RouteOptions(); o.usual = ways; return o }

    func testTheUsualWayIsChosenAndTheFastestComesSecond() throws {
        let (fast, other) = try routes()
        let ways = habit(try XCTUnwrap(other.edge_ids))
        let answer = engine.route(trip(options(ways)))
        let got = try XCTUnwrap(answer.route)
        XCTAssertEqual(got.edge_ids, other.edge_ids)
        XCTAssertEqual(got.duration_s, other.duration_s, accuracy: 0.01)  // the cost that steered the choice is in no reported time
        let t = try XCTUnwrap(got.usual)
        XCTAssertEqual(t.fastest_duration_s, fast.duration_s, accuracy: 0.01)
        XCTAssertEqual(t.extra_s, got.duration_s - fast.duration_s, accuracy: 0.01)
        XCTAssertLessThanOrEqual(t.extra_s, t.cap_s)
        XCTAssertEqual(answer.routes?.map { $0.edge_ids }, [other.edge_ids, fast.edge_ids])
        XCTAssertNil(answer.routes?[1].usual)
    }

    /// Nothing to prefer, the habit is the fastest route, or too few drives: the answer is what it was without the option.
    func testNothingChangesWithoutAHabitThatDiffers() throws {
        let (fast, other) = try routes()
        let plain = bytes(engine.route(trip()))
        XCTAssertEqual(bytes(engine.route(trip(options([:])))), plain)
        XCTAssertEqual(bytes(engine.route(trip(options(habit(try XCTUnwrap(fast.edge_ids)))))), plain)
        XCTAssertTrue(habit(try XCTUnwrap(other.edge_ids), drives: 3).isEmpty)
        // And the engine is left as it was.
        _ = engine.route(trip(options(habit(try XCTUnwrap(other.edge_ids)))))
        XCTAssertEqual(bytes(engine.route(trip())), plain)
    }

    func testAUsualWayThatCostsTooMuchIsNotTaken() throws {
        let (fast, other) = try routes()
        let ways = habit(try XCTUnwrap(other.edge_ids))
        let was = engine.usualParams
        defer { engine.usualParams = was }
        engine.usualParams.min_cap_s = 1; engine.usualParams.max_cap_s = 1
        let got = try XCTUnwrap(engine.route(trip(options(ways))).route)
        XCTAssertEqual(got.edge_ids, fast.edge_ids)
        XCTAssertNil(got.usual)
    }

    /// Beginner routes, "Avoid hard lefts" and heavy trucks keep their own routing.
    func testOtherRoutingChoicesWin() throws {
        let (_, other) = try routes()
        let ways = habit(try XCTUnwrap(other.edge_ids))
        XCTAssertTrue(engine.wantsUsualWays(trip(options(ways))))
        var calm = options(ways); calm.calm = true
        var lefts = options(ways); lefts.no_hard_lefts = true
        for o in [calm, lefts] { XCTAssertFalse(engine.wantsUsualWays(trip(o))) }
        var truck = trip(options(ways))
        truck.vehicle = Vehicle(height_m: 4, weight_kg: 30_000, hgv: true)
        XCTAssertFalse(engine.wantsUsualWays(truck))
        var far = trip(options(ways)); far.destination = Coordinate(lat: 37.5, lon: -78.9)
        XCTAssertFalse(engine.wantsUsualWays(far))
    }

    func testUsualWaysNeedRepeatsAndAClearFavourite() {
        var h = DrivingHistory()
        func drive(_ context: String, _ choice: String, _ n: Int) { for _ in 0..<n { h.record(JunctionChoice(context: context, choice: choice)) } }
        drive("1/10/0", "20/2", 4)
        drive("2/10/0", "20/2", 3)
        drive("3/10/0", "20/2", 5); drive("3/10/0", "30/6", 4)
        drive("4/10/0", "20/2", 8); drive("4/10/0", "30/6", 2)
        XCTAssertEqual(h.usualWays(), ["1/10/0": "20/2", "4/10/0": "20/2"])
    }
}
