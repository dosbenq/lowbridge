import Foundation
import XCTest
@testable import LowbridgeEngine

/// NAV-2: alternatives, live traffic and closures on a trip planned from cells (Durham fixture cells, see CellTests), and the pieces under them:
/// the rest-of-route costing and the move of an overlay between two joins. Flow tiles are synthetic.
final class Nav2Tests: XCTestCase {
    func router() throws -> CellRouter { CellRouter(store: try CellStore(root: CellTests.root), config: CorridorConfig(parsing: "mid,end2,pop")) }

    func overlay(_ e: Engine, _ pieces: [SyntheticFlow.Piece]) -> TrafficOverlay {
        var ids = Set<TileID>()
        for p in pieces { for q in p.pts { ids.insert(.containing(lat: q.lat, lon: q.lon, z: 12)) } }
        return e.trafficOverlay(tiles: ids.sorted().map { ($0, SyntheticFlow.tile($0, SyntheticFlow.touching($0, pieces))) }, age_s: 0, source: "synthetic").0
    }

    func testRemainingOfTheWholeRouteIsItsDurationAndShrinksAlongIt() throws {
        let r = try router()
        var req = CellTests.trips[0]; req.options = RouteOptions(intersection_costs: true)
        let (resp, _) = try r.route(req)
        let route = try XCTUnwrap(resp.route), e = try XCTUnwrap(r.lastEngine)
        let all = try XCTUnwrap(e.remaining(of: route, from: 0, request: req))
        XCTAssertEqual(all.duration_s, route.duration_s, accuracy: 1.5)
        XCTAssertEqual(all.delay_s, 0, accuracy: 1e-6)
        var last = all.duration_s
        for f in [0.2, 0.5, 0.8, 0.99] {
            let x = try XCTUnwrap(e.remaining(of: route, from: route.distance_m * f, request: req)).duration_s
            XCTAssertLessThan(x, last); last = x
        }
        for f in [0.25, 0.5, 0.75] {  // the rest of a route is about what is left of its distance (no speed changes in this fixture to speak of)
            let x = try XCTUnwrap(e.remaining(of: route, from: route.distance_m * f, request: req)).duration_s
            XCTAssertEqual(x / route.duration_s, 1 - f, accuracy: 0.2, "at \(f)")
        }
        XCTAssertEqual(last, route.duration_s * 0.01, accuracy: route.duration_s * 0.1 + 5)
    }

    func testAJamIsSeenInTheRemainingTimeOnlyWhereItIsAhead() throws {
        let r = try router()
        var req = CellTests.trips[0]; req.options = RouteOptions(intersection_costs: true)
        let route = try XCTUnwrap(try r.route(req).response.route), e = try XCTUnwrap(r.lastEngine)
        let jam = SyntheticFlow.stretch(of: route, fromM: route.distance_m * 0.4, toM: route.distance_m * 0.7, rel: 0.2, id: "jam")
        var q = req; q.traffic = overlay(e, jam)
        XCTAssertGreaterThan(q.traffic!.edges.count, 0)
        let before = try XCTUnwrap(e.remaining(of: route, from: route.distance_m * 0.1, request: q))
        let after = try XCTUnwrap(e.remaining(of: route, from: route.distance_m * 0.8, request: q))
        XCTAssertGreaterThan(before.delay_s, 20)
        XCTAssertEqual(after.delay_s, 0, accuracy: 1e-6)
        // the engine's own route under the same overlay: its traffic delay is what remaining() says of the same edges
        let live = try XCTUnwrap(e.route(q).route)
        if live.edge_ids == route.edge_ids { XCTAssertEqual(live.traffic?.delay_s ?? 0, try XCTUnwrap(e.remaining(of: route, from: 0, request: q)).delay_s, accuracy: 1.5) }
    }

    func testAClosureAheadIsCountedAndTheRouteAroundAvoidsIt() throws {
        let r = try router()
        var req = CellTests.trips[0]; req.options = RouteOptions(intersection_costs: true)
        let route = try XCTUnwrap(try r.route(req).response.route), e = try XCTUnwrap(r.lastEngine)
        let cl = SyntheticFlow.stretch(of: route, fromM: route.distance_m * 0.45, toM: route.distance_m * 0.55, rel: 0.05, closed: true, id: "c")
        var q = req; q.traffic = overlay(e, cl)
        XCTAssertFalse((q.traffic!.closed ?? []).isEmpty)
        XCTAssertGreaterThan(try XCTUnwrap(e.remaining(of: route, from: 0, request: q)).closedAhead, 0)
        XCTAssertEqual(try XCTUnwrap(e.remaining(of: route, from: route.distance_m * 0.8, request: q)).closedAhead, 0)
        let (resp, _, _) = try XCTUnwrap(try r.routeLoaded(q))
        XCTAssertEqual(resp.route?.traffic?.closed_edges, 0, "the route on the loaded roads avoids the closed edges")
        XCTAssertNotEqual(resp.route?.edge_ids, route.edge_ids)
    }

    func again0(_ q: RouteRequest) -> RouteRequest { var a = q; a.options?.alternatives = 0; return a }
    static func stranger() throws -> Engine { try Engine(graphPath: CellTests.durham) }

    func testWiderJoinGivesAlternativesAndKeepsTheLoadedRoadsForLaterRequests() throws {
        let r = try router()
        var req = CellTests.trips[0]; req.options = RouteOptions(intersection_costs: true)
        let first = try XCTUnwrap(try r.route(req).response.route)
        req.options?.alternatives = 3
        let (resp, wide, st) = try XCTUnwrap(try r.routeWithAlternatives(req))
        let routes = try XCTUnwrap(resp.routes)
        XCTAssertEqual(routes[0].duration_s, first.duration_s, accuracy: 0.5, "the same best route on the wider graph")
        XCTAssertGreaterThan(routes.count, 1, "Durham has other ways across town")
        XCTAssertLessThanOrEqual(routes.count, 4)
        for a in routes.dropFirst() { XCTAssertGreaterThanOrEqual(a.duration_s, routes[0].duration_s); XCTAssertLessThan(a.duration_s, routes[0].duration_s * 1.3) }
        XCTAssertGreaterThan(st.edges, 0)
        let narrow = try XCTUnwrap(r.lastEngine)
        XCTAssertFalse(narrow === wide, "the narrow graph stays the loaded one until the caller commits")
        XCTAssertNotNil(try r.routeLoaded(again0(req), on: narrow)); XCTAssertNotNil(try r.routeLoaded(again0(req), on: wide))
        XCTAssertNil(try r.routeLoaded(again0(req), on: try Self.stranger()), "an engine of another graph is refused")
        XCTAssertTrue(r.commitWide(wide)); XCTAssertTrue(r.lastEngine === wide)
        // later requests (traffic, reroutes) use the wider graph
        var again = req; again.options?.alternatives = 0
        let (r2, e2, _) = try XCTUnwrap(try r.routeLoaded(again))
        XCTAssertTrue(e2 === wide); XCTAssertEqual(r2.route?.duration_s ?? 0, routes[0].duration_s, accuracy: 0.5)
    }

    func testAnOverlayMovesBetweenTwoJoinsOfTheSameRoads() throws {
        let r = try router()
        var req = CellTests.trips[0]; req.options = RouteOptions(intersection_costs: true)
        let route = try XCTUnwrap(try r.route(req).response.route), narrow = try XCTUnwrap(r.lastEngine)
        let jam = SyntheticFlow.stretch(of: route, fromM: route.distance_m * 0.3, toM: route.distance_m * 0.8, rel: 0.25, id: "j")
        let cl = SyntheticFlow.stretch(of: route, fromM: route.distance_m * 0.5, toM: route.distance_m * 0.52, rel: 0.05, closed: true, id: "c")
        let ov = overlay(narrow, jam + cl)
        req.options?.alternatives = 2
        let (wideResp, wide, _) = try XCTUnwrap(try r.routeWithAlternatives(req))
        XCTAssertFalse(wide === narrow)
        let moved = wide.translate(ov, from: narrow)
        XCTAssertEqual(moved.edges.count, ov.edges.count, accuracy: Int(Double(ov.edges.count) * 0.05) + 1, "nearly every covered edge is found by (way, nodes)")
        XCTAssertEqual(moved.closed?.count ?? 0, ov.closed?.count ?? 0, accuracy: 1)
        // the same driving, costed on each graph under its own copy of the overlay: the delay is the same
        let wideRoute = try XCTUnwrap(wideResp.route)
        XCTAssertEqual(wideRoute.duration_s, route.duration_s, accuracy: 0.5)
        var qn = req; qn.options?.alternatives = 0; qn.traffic = ov
        var qw = qn; qw.traffic = moved
        let dn = try XCTUnwrap(narrow.remaining(of: route, from: 0, request: qn)), dw = try XCTUnwrap(wide.remaining(of: wideRoute, from: 0, request: qw))
        XCTAssertGreaterThan(dn.delay_s, 30)
        XCTAssertEqual(dw.delay_s, dn.delay_s, accuracy: dn.delay_s * 0.05 + 1)
        XCTAssertEqual(dw.closedAhead, dn.closedAhead)
        // the unmoved overlay would hit other edges: translation is what makes the two agree
        XCTAssertEqual(moved.graph_built_at, wide.info.built_at.isEmpty ? nil : wide.info.built_at)
    }
}
