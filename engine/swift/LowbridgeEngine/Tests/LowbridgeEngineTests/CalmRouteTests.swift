import Foundation
import XCTest
@testable import LowbridgeEngine

/// ND-5 (hard turns marked on a route) and ND-6 (calmer route for a Beginner, inside a cap), on small fixture graphs.
final class CalmRouteTests: XCTestCase {
    func model(_ f: Fixture, _ name: String = #function) throws -> IntersectionModel {
        let path = tmpPath(name); try f.write(path)
        return IntersectionModel(try Graph(path: path))
    }

    // MARK: ND-5: what counts as hard

    func testLeftAcrossTrafficIsMarkedButNotARightTurnOrAStraightRoad() throws {
        let (f, e) = plus(), id = f.ids, m = try model(f)
        func kinds(_ a: String, _ b: String) -> [String] { m.hardKinds(id[e[a]!], id[e[b]!]) }
        XCTAssertEqual(kinds("S0", "0W"), [HardKind.leftAcross])
        XCTAssertEqual(kinds("S0", "0E"), [])
        XCTAssertEqual(kinds("S0", "0N"), [])
        XCTAssertEqual(kinds("W0", "0N"), [HardKind.leftAcross])  // the same from every approach
    }

    func testLeftOutOfAOneWayRoadCrossesNothing() throws {
        var f = Fixture()
        f.nodes = [(36.0, -79.0), (35.999, -79.0), (36.0, -79.0012), (36.0, -78.9988), (36.001, -79.0)]
        let into = f.edge(1, 0, 10_000)  // one-way, northbound into the junction
        let (_, west) = f.road(0, 2, 10_000), (_, east) = f.road(0, 3, 10_000)
        _ = f.road(0, 4, 10_000)
        let id = f.ids, m = try model(f)
        XCTAssertEqual(m.hardKinds(id[into], id[west]), [])  // nothing oncoming on the road it leaves
        XCTAssertEqual(m.hardKinds(id[into], id[east]), [])
    }

    func testLeftHandTrafficMirrorsIt() throws {
        let (f, e) = plus(country: "GB"), id = f.ids, m = try model(f)
        XCTAssertEqual(m.hardKinds(id[e["S0"]!], id[e["0E"]!]), [HardKind.leftAcross])  // across oncoming traffic is a right turn there
        XCTAssertEqual(m.hardKinds(id[e["S0"]!], id[e["0W"]!]), [])
    }

    func testRoundaboutIsNotAHardLeft() throws {
        var (f, e) = plus()
        for k in ["0W", "W0", "S0", "0S"] { f.edges[e[k]!].flags = EdgeFlag.roundabout }
        let id = f.ids, m = try model(f)
        XCTAssertEqual(m.hardKinds(id[e["S0"]!], id[e["0W"]!]), [])
    }

    func testRampOntoAMotorwayIsAMergeAndTheExitIsNot() throws {
        var f = Fixture()
        // Motorway M0 -> M1 -> M2 going east; a ramp R0 -> M1 joins it from the south; an exit leaves it again from M1 to X.
        f.nodes = [(36.0, -79.002), (36.0, -79.0), (36.0, -78.998), (35.999, -79.001), (35.999, -78.999)]
        let main0 = f.edge(0, 1, 10_000, roadClass: 0), main1 = f.edge(1, 2, 10_000, roadClass: 0)
        let ramp = f.edge(3, 1, 10_000, flags: EdgeFlag.link, roadClass: 0), exit = f.edge(1, 4, 10_000, flags: EdgeFlag.link, roadClass: 0)
        let id = f.ids, m = try model(f)
        XCTAssertEqual(m.hardKinds(id[ramp], id[main1]), [HardKind.merge])
        XCTAssertEqual(m.hardKinds(id[main0], id[main1]), [])
        XCTAssertEqual(m.hardKinds(id[main0], id[exit]), [])
    }

    func testTurnBetweenTwoBigRoadsIsALargeIntersection() throws {
        let (f, e) = plus(ns: 2, ew: 2), id = f.ids, m = try model(f)
        XCTAssertEqual(m.hardKinds(id[e["S0"]!], id[e["0E"]!]), [HardKind.large])
        XCTAssertEqual(m.hardKinds(id[e["S0"]!], id[e["0W"]!]), [HardKind.leftAcross, HardKind.large])
        XCTAssertEqual(m.hardKinds(id[e["S0"]!], id[e["0N"]!]), [])
        let (g, ge) = plus(ns: 2, ew: 6), gm = try model(g)
        XCTAssertEqual(gm.hardKinds(g.ids[ge["S0"]!], g.ids[ge["0E"]!]), [])  // a big road onto a residential street
    }

    // MARK: ND-6: the calm route

    /// From S north to the junction J; the fast way turns left (west) at J and takes the road to T (20 s plus the left turn, about 11 s);
    /// the other way turns right (east) and goes round on bends, with no junction, to join the same road at T (about 5 s longer).
    func engine(roundTrip: UInt32 = 14_000) throws -> Engine {
        var f = Fixture()
        f.bbox = [-79.1, 35.9, -78.9, 36.1]
        f.nodes = [(36.0, -79.0), (35.999, -79.0), (36.0, -79.0012), (36.0, -78.9988), (36.002, -78.9988), (36.002, -79.0012), (36.0012, -79.0012)]
        // 0 = J, 1 = S, 2 = W, 3 = E, 4 = P, 5 = Q, 6 = T
        f.road(1, 0, 10_000, name: "South"); f.road(0, 2, 5_000, name: "West"); f.road(2, 6, 5_000, name: "To T")
        f.road(0, 3, 5_000, name: "East")
        f.road(3, 4, roundTrip / 3, name: "Round 1"); f.road(4, 5, roundTrip / 3, name: "Round 2"); f.road(5, 6, roundTrip - 2 * (roundTrip / 3), name: "Round 3")
        let path = tmpPath("calm"); try f.write(path)
        var p = IntersectionParams(); p.minor_road_s_per_km = 0
        return try Engine(graphPath: path, intersectionParams: p)
    }
    func request(calm: Bool?) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.9992, lon: -79.0), destination: Coordinate(lat: 36.0008, lon: -79.0012))
        r.start_heading_deg = 0
        r.options = RouteOptions()
        r.options?.calm = calm
        return r
    }

    func testRouteCarriesItsHardTurnsOnTheManeuverToo() throws {
        let e = try engine(), r = try XCTUnwrap(e.route(request(calm: nil)).route)
        XCTAssertTrue(r.maneuvers.contains { $0.street_name == "West" || $0.street_name == "To T" })
        XCTAssertEqual(r.hard_turns?.count, 1)
        XCTAssertEqual(r.hard_turns?.first?.kinds, [HardKind.leftAcross])
        let mi = try XCTUnwrap(r.hard_turns?.first?.maneuver_index)
        XCTAssertEqual(r.maneuvers[mi].hard, [HardKind.leftAcross])
        XCTAssertEqual(r.maneuvers[mi].modifier?.contains("left"), true)
        XCTAssertNil(r.tradeoff)
        XCTAssertEqual(HardCounts(r.hard_turns).left_across_traffic, 1)
    }

    func testCalmTakesTheRightTurnWhenItIsInsideTheCapAndReportsOrdinaryTimes() throws {
        let e = try engine(), resp = e.route(request(calm: true))
        let rs = try XCTUnwrap(resp.routes)
        XCTAssertEqual(rs.count, 2, "\(String(describing: resp.route?.tradeoff)) \(String(describing: resp.error)) hard=\(String(describing: resp.route?.hard_turns))")
        guard rs.count == 2 else { return }
        let calm = rs[0], fast = rs[1]
        XCTAssertEqual(rs.count, 2)
        XCTAssertEqual(resp.route?.edge_ids, calm.edge_ids)
        XCTAssertTrue(calm.maneuvers.contains { $0.street_name == "East" })
        XCTAssertTrue(fast.maneuvers.contains { $0.street_name == "West" })
        let plain = try XCTUnwrap(e.route(request(calm: nil)).route)
        XCTAssertEqual(fast.duration_s, plain.duration_s, accuracy: 0.001)  // the fastest is exactly the ordinary route
        let t = try XCTUnwrap(calm.tradeoff)
        XCTAssertEqual(t.chosen, "calm"); XCTAssertNil(t.reason)
        XCTAssertEqual(t.extra_s, calm.duration_s - fast.duration_s, accuracy: 0.001)
        XCTAssertGreaterThan(t.extra_s, 2); XCTAssertLessThan(t.extra_s, 8)  // about 5 s: the 24 s of calm cost is not in the reported time
        XCTAssertEqual(t.cap_s, 0.2 * fast.duration_s, accuracy: 0.001)
        XCTAssertEqual(t.fastest.left_across_traffic, 1); XCTAssertEqual(t.route.total, 0); XCTAssertEqual(t.fewer.left_across_traffic, 1)
        XCTAssertEqual(t.strength, 1)
        XCTAssertEqual(t.summary, "About the same time, 1 fewer left turn across traffic")
        XCTAssertNil(fast.tradeoff)
        XCTAssertEqual(resp.meta.intersection_costs, true)
    }

    func testCalmKeepsTheFastestWhenTheCalmerRouteIsOverTheCap() throws {
        let e = try engine(roundTrip: 40_000)
        e.calmParams.left_across_s = 100  // strong enough that the long way round would win at full and half strength
        let resp = e.route(request(calm: true)), r = try XCTUnwrap(resp.route)
        XCTAssertEqual(resp.routes?.count, 1)
        XCTAssertTrue(r.maneuvers.contains { $0.street_name == "West" })
        let t = try XCTUnwrap(r.tradeoff)
        XCTAssertEqual(t.chosen, "fastest"); XCTAssertEqual(t.reason, "over_cap"); XCTAssertEqual(t.extra_s, 0)
        XCTAssertEqual(t.fewer.total, 0)
        XCTAssertTrue(t.summary.hasPrefix("No calmer route within"))
    }

    func testTripOverTheLengthLimitGetsNoCalmSearch() throws {
        let e = try engine()
        e.calmParams.max_fastest_s = 10
        let resp = e.route(request(calm: true)), r = try XCTUnwrap(resp.route)
        XCTAssertEqual(resp.routes?.count, 1)
        XCTAssertEqual(r.tradeoff?.chosen, "fastest"); XCTAssertEqual(r.tradeoff?.reason, "too_long")
        XCTAssertTrue(r.maneuvers.contains { $0.street_name == "West" })
    }

    func testAlreadyCalmFastestIsReturnedAsIs() throws {
        let e = try engine()
        var req = request(calm: true)
        req.destination = Coordinate(lat: 35.9996, lon: -79.0)  // straight back down the road it started on: no junction at all
        req.origin = Coordinate(lat: 35.9992, lon: -79.0)
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertEqual(r.tradeoff?.chosen, "fastest")
        XCTAssertEqual(r.tradeoff?.reason, "already_calm")
    }

    func testCalmIsIgnoredForWaypointsHeavyTrucksAndWithoutTurnCosts() throws {
        let e = try engine()
        var req = request(calm: true)
        req.options?.intersection_costs = false
        XCTAssertNil(e.route(req).route?.tradeoff); XCTAssertNil(e.route(req).routes)
        req.options?.intersection_costs = nil
        req.vehicle = Vehicle(hgv: true)
        XCTAssertNil(e.route(req).route?.tradeoff)
        req.vehicle = nil
        req.waypoints = [Coordinate(lat: 36.0, lon: -78.9988)]
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertNil(r.tradeoff)
        XCTAssertNotNil(r.hard_turns)  // the legs' hard turns are joined
    }

    func testNormalRoutesDoNotChangeWhenCalmIsOff() throws {
        let e = try engine()
        let a = try XCTUnwrap(e.route(request(calm: nil)).route), b = try XCTUnwrap(e.route(request(calm: false)).route)
        XCTAssertEqual(a.edge_ids, b.edge_ids); XCTAssertEqual(a.duration_s, b.duration_s)
        _ = e.route(request(calm: true))
        let c = try XCTUnwrap(e.route(request(calm: nil)).route)  // after a calm request the ordinary search is the same
        XCTAssertEqual(a.edge_ids, c.edge_ids); XCTAssertEqual(a.duration_s, c.duration_s)
    }
}
