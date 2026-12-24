import XCTest
@testable import LowbridgeEngine

/// LB-052: avoid tolls, highways and ferries are strong penalties, never hard closures.
final class AvoidTests: XCTestCase {
    // Fast road 2 -> 3 (100 s) with the given flags / class, next to a slow way round 2 -> 0 -> 1 -> 3 (302 s); `detour: false` removes it.
    func engine(flags: UInt16 = 0, roadClass: UInt8 = 6, detour: Bool = true) throws -> Engine {
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.945, -78.90), (35.90, -78.899), (35.945, -78.899)]
        f.edge(2, 3, 100_000, name: "Fast Road", flags: flags, roadClass: roadClass)
        if detour { f.road(0, 1, 300_000, name: "Slow Road"); f.road(2, 0, 1_000); f.road(3, 1, 1_000) }
        let p = tmpPath("avoid"); try f.write(p); return try Engine(graphPath: p, intersectionParams: .atTheLimit)
    }
    func request(_ o: RouteOptions?) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.90, lon: -78.899), destination: Coordinate(lat: 35.945, lon: -78.899)); r.options = o; return r
    }

    func testEachOptionDetoursAndTimeExcludesPenalty() throws {
        let cases: [(UInt16, UInt8, RouteOptions)] = [(EdgeFlag.toll, 6, RouteOptions(avoid_tolls: true)),
            (EdgeFlag.ferry, 6, RouteOptions(avoid_ferries: true)), (0, 0, RouteOptions(avoid_highways: true))]
        for (fl, cls, opt) in cases {
            let e = try engine(flags: fl, roadClass: cls)
            XCTAssertEqual(e.route(request(nil)).route?.duration_s ?? -1, 100, accuracy: 0.01)
            let r = try XCTUnwrap(e.route(request(opt)).route)
            XCTAssertEqual(r.duration_s, 302, accuracy: 0.01)  // the detour at its real time
            XCTAssertTrue(r.warnings.isEmpty)
            // Another option does not avoid this one.
            XCTAssertEqual(e.route(request(RouteOptions(avoid_tolls: fl != EdgeFlag.toll, avoid_highways: cls != 0, avoid_ferries: fl != EdgeFlag.ferry))).route?.duration_s ?? -1, 100, accuracy: 0.01)
        }
    }

    func testStillRoutesWithWarningWhenUnavoidable() throws {
        for (fl, cls, opt, code) in [(EdgeFlag.toll, UInt8(6), RouteOptions(avoid_tolls: true), "toll_not_avoided"),
                                     (EdgeFlag.ferry, 6, RouteOptions(avoid_ferries: true), "ferry_not_avoided"),
                                     (0, 0, RouteOptions(avoid_highways: true), "highway_not_avoided")] {
            let r = try XCTUnwrap(engine(flags: fl, roadClass: cls, detour: false).route(request(opt)).route)
            XCTAssertEqual(r.duration_s, 100, accuracy: 0.01)
            XCTAssertEqual(r.warnings.map { $0.code }, [code])
            XCTAssertTrue(r.warnings[0].message.contains("Fast Road"))
        }
    }

    // Leaving the bridge for the island only skips part of the tolled stretch: the driver pays anyway, so stay on the bridge.
    func testStaysOnTheBridgeWhenTheTollCannotBeAvoided() throws {
        var f = Fixture()
        f.nodes = [(36, -79.00), (36, -78.98), (36, -78.975), (36, -78.965), (36.001, -78.9775)]
        f.edge(0, 1, 80_000, name: "Bridge", flags: EdgeFlag.toll)
        f.edge(1, 2, 20_000, name: "Bridge", flags: EdgeFlag.toll)
        f.edge(2, 3, 30_000, name: "Bridge")
        f.edge(1, 4, 45_000, name: "Island"); f.edge(4, 2, 45_000, name: "Island")
        let path = tmpPath("island"); try f.write(path)
        let e = try Engine(graphPath: path, intersectionParams: .atTheLimit)
        var req = RouteRequest(origin: Coordinate(lat: 36, lon: -79), destination: Coordinate(lat: 36, lon: -78.965))
        let ordinary = try XCTUnwrap(e.route(req).route)
        req.options = RouteOptions(avoid_tolls: true)
        let avoided = try XCTUnwrap(e.route(req).route)
        XCTAssertEqual(avoided.edge_ids, ordinary.edge_ids)
        XCTAssertEqual(avoided.duration_s, ordinary.duration_s)
        XCTAssertEqual(avoided.warnings.map(\.code), ["toll_not_avoided"])
        XCTAssertEqual(avoided.warnings.first?.message, "Could not avoid the toll road Bridge")
    }

    func testPenaltyIsFiniteAndComposesWithHeading() throws {
        // A 10x detour is still taken (penalty = 10x + 1 min), a 100x one is not.
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.945, -78.90), (35.90, -78.899), (35.945, -78.899)]
        f.edge(2, 3, 100_000, flags: EdgeFlag.toll); f.road(0, 1, 5_000_000); f.road(2, 0, 1_000); f.road(3, 1, 1_000)
        let p = tmpPath("avoid2"); try f.write(p)
        let r = try XCTUnwrap(Engine(graphPath: p, intersectionParams: .atTheLimit).route(request(RouteOptions(avoid_tolls: true))).route)
        XCTAssertEqual(r.warnings.map { $0.code }, ["toll_not_avoided"])
        XCTAssertEqual(r.duration_s, 100, accuracy: 0.01)
    }

    /// LB-101: the builder bakes the boarding wait into the weight of the ferry edge that boards, so a ferry is
    /// only chosen when it beats the road even with the wait, and `duration_s` is the full weight (wait included).
    func testBoardingWaitIsSearchCostAndReportedTime() throws {
        func run(road: UInt32, avoid: Bool = false) throws -> Route {
            var f = Fixture()
            f.nodes = [(35.90, -78.90), (35.945, -78.90), (35.90, -78.899), (35.945, -78.899)]
            f.edge(2, 3, 1_500_000, name: "Ferry", flags: EdgeFlag.ferry, roadClass: 255)  // 5 min crossing + 20 min boarding
            f.road(0, 1, road - 2_000, name: "Road"); f.road(2, 0, 1_000); f.road(3, 1, 1_000)
            let p = tmpPath("ferry"); try f.write(p)
            return try XCTUnwrap(Engine(graphPath: p, intersectionParams: .atTheLimit).route(request(avoid ? RouteOptions(avoid_ferries: true) : nil)).route)
        }
        XCTAssertEqual(try run(road: 1_600_000).duration_s, 1_500, accuracy: 0.01)  // the ferry still wins: 25 min vs 26.7
        XCTAssertEqual(try run(road: 1_400_000).duration_s, 1_400, accuracy: 0.01)  // a 23 min road beats a 5 min crossing + 20 min wait
        XCTAssertEqual(try run(road: 1_600_000, avoid: true).duration_s, 1_600, accuracy: 0.01)
    }
}
