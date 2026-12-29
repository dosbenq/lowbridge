import Foundation
import XCTest
@testable import LowbridgeEngine

/// "Avoid hard lefts" (`options.no_hard_lefts`): what counts, and the route the engine takes instead, on small fixture graphs.
final class HardLeftTests: XCTestCase {
    func model(_ f: Fixture, _ name: String = #function) throws -> LeftTurnModel {
        let path = tmpPath(name); try f.write(path)
        let m = IntersectionModel(try Graph(path: path))
        models.append(m)  // the left-turn model borrows its records
        return m.leftTurns
    }
    private var models: [IntersectionModel] = []

    // MARK: what counts

    /// The four-way junction of `plus`: east-west is the big road (secondary), north-south a side street.
    func crossing(signal: Bool = false, ew: UInt8 = 3, country: String = "US") -> (Fixture, (String, String) -> (Int, Int)) {
        let (fx, e) = plus(country: country, ns: 6, ew: ew)
        var f = fx
        if signal { f.signals = [0] }
        let id = f.ids
        return (f, { (id[e[$0]!], id[e[$1]!]) })
    }

    func testLeftOntoAndOffABigRoadWithoutALightIsHard() throws {
        let (f, t) = crossing(), m = try model(f)
        func hard(_ a: String, _ b: String) -> Bool { let (x, y) = t(a, b); return m.isHard(x, y) }
        XCTAssertTrue(hard("S0", "0W"))   // out of the side street, onto the big road
        XCTAssertTrue(hard("E0", "0S"))   // off the big road, across its oncoming lane
        XCTAssertTrue(hard("S0", "0S"))   // turning round at the junction
        XCTAssertFalse(hard("S0", "0E"))  // a right turn
        XCTAssertFalse(hard("S0", "0N"))  // straight over
        XCTAssertFalse(hard("E0", "0W"))  // along the big road
    }

    func testALightOrTwoSideStreetsMakeItNotCount() throws {
        for (signal, ew) in [(true, UInt8(3)), (false, UInt8(6))] {
            let (f, t) = crossing(signal: signal, ew: ew), m = try model(f, "lit-\(signal)-\(ew)")
            let (a, k) = t("S0", "0W")
            XCTAssertFalse(m.isHard(a, k), "signal \(signal), class \(ew)")
        }
    }

    func testAllWayStopCountsAsControlledButAStopOnMyOwnRoadOnlyDoesNot() throws {
        var (f, e) = plus(ns: 6, ew: 3)
        f.features = [(e["S0"]!, 1, 1, 1, "")]
        var id = f.ids, m = try model(f, "one-stop")
        XCTAssertTrue(m.isHard(id[e["S0"]!], id[e["0W"]!]))
        f.features = ["N0", "E0", "S0", "W0"].map { (e[$0]!, 1, 1, 1, "") }
        id = f.ids; m = try model(f, "stops")
        XCTAssertFalse(m.isHard(id[e["S0"]!], id[e["0W"]!]))
        f.features = [(e["S0"]!, 1, 1, 1, "all")]
        id = f.ids; m = try model(f, "tagged")
        XCTAssertFalse(m.isHard(id[e["S0"]!], id[e["0W"]!]))
    }

    func testASignAtTheJunctionItselfIsNotTheBigRoadsStop() throws {
        var (f, e) = plus(ns: 6, ew: 3)
        f.features = ["N0", "E0", "S0", "W0"].map { (e[$0]!, 1, 1, 0, "") }  // no direction, at the node: read for the side street only
        let id = f.ids, m = try model(f)
        XCTAssertTrue(m.isHard(id[e["S0"]!], id[e["0W"]!]))
    }

    func testASignalOnTheApproachNearTheJunctionCounts() throws {
        var (f, e) = plus(ns: 6, ew: 3)
        f.features = [(e["W0"]!, 0.98, 3, 0, "")]  // 2 m before the junction, on another arm
        let id = f.ids, m = try model(f)
        XCTAssertFalse(m.isHard(id[e["S0"]!], id[e["0W"]!]))
    }

    func testLeftHandTrafficMirrorsIt() throws {
        let (f, t) = crossing(country: "GB"), m = try model(f)
        let (a, right) = t("S0", "0E"), (b, left) = t("S0", "0W")
        XCTAssertTrue(m.isHard(a, right))
        XCTAssertFalse(m.isHard(b, left))
    }

    func testOneWayStreetsCrossNothingButTheOtherSideOfADividedRoadDoes() throws {
        // A one-way street turning left into a one-way street.
        var f = Fixture()
        f.nodes = [(36.0, -79.0), (35.999, -79.0), (36.0, -79.0012), (36.0, -78.9988)]
        let into = f.edge(1, 0, 10_000, roadClass: 2), west = f.edge(0, 2, 10_000, roadClass: 2)
        _ = f.edge(3, 0, 10_000, roadClass: 2)
        var id = f.ids, m = try model(f, "one-way")
        XCTAssertFalse(m.isHard(id[into], id[west]))
        // A divided road: eastbound at lat 36.0, westbound 20 m north, joined by a short median piece at lon -79.0.
        f = Fixture()
        f.nodes = [(36.0, -79.0), (36.00018, -79.0), (36.0, -79.0012), (36.0, -78.9988), (36.00018, -78.9988), (36.00018, -79.0012), (36.0012, -79.0)]
        func oneWay(_ u: Int, _ v: Int) -> Int { let i = f.edge(u, v, 10_000, name: "Big Road", roadClass: 2); return i }
        let eastIn = oneWay(2, 0); _ = oneWay(0, 3); _ = oneWay(4, 1); let westOut = oneWay(1, 5)
        let (median, _) = f.road(0, 1, 200), (_, sideIn) = f.road(1, 6, 10_000)
        _ = sideIn
        id = f.ids; m = try model(f, "divided")
        XCTAssertTrue(m.isHard(id[eastIn], id[median]))    // left off the near side: the westbound lanes are still to cross
        XCTAssertFalse(m.isHard(id[eastIn], id[westOut]))  // not a turn of this junction's two edges
    }

    func testABendOfTheSameRoadIsNotATurn() throws {
        // The big road comes from the south and bends west; a residential street goes on north.
        var f = Fixture()
        f.nodes = [(36.0, -79.0), (35.999, -79.0), (36.0, -79.0012), (36.001, -79.0)]
        let (_, up) = f.road(0, 1, 10_000, name: "Hwy"), (west, _) = f.road(0, 2, 10_000, name: "Hwy")
        _ = f.road(0, 3, 10_000, name: "Side")
        for i in [up, up - 1, west, west + 1] { f.edges[i].roadClass = 2 }
        var id = f.ids, m = try model(f, "bend")
        XCTAssertFalse(m.isHard(id[up], id[west]))
        for i in [west, west + 1] { f.edges[i].name = "Other" }  // a different road: a real left
        id = f.ids; m = try model(f, "turn")
        XCTAssertTrue(m.isHard(id[up], id[west]))
    }

    // MARK: the route

    /// From S north up a side street. The fastest way turns left onto the big road at J, where there is no light. The other way turns off
    /// before J and joins the big road at W, where there is one. `detour`: the length of the middle piece of that way, decimetres of time.
    /// Weights are milliseconds (about 40 km/h); lengths come from the points.
    func engine(detour: UInt32 = 10_000, signalAtW: Bool = true) throws -> Engine {
        var f = Fixture()
        f.bbox = [-79.1, 35.9, -78.9, 36.1]
        // 0 = J, 1 = S, 2 = M (half way), 3 = L (west of M), 4 = W, 5 = D (west end), 6 = E (east end)
        f.nodes = [(36.0, -79.0), (35.998, -79.0), (35.999, -79.0), (35.999, -79.0012), (36.0, -79.0012), (36.0, -79.0030), (36.0, -78.9980)]
        f.road(1, 2, 10_000, name: "South")
        f.road(2, 0, 10_000, name: "South")
        f.road(2, 3, 10_000, name: "Back")
        f.road(3, 4, detour, name: "Back Two")
        for (u, v, t) in [(0, 4, UInt32(10_000)), (4, 5, 15_000), (0, 6, 16_000)] {
            let (a, b) = f.road(u, v, t, name: "Big Road")
            f.edges[a].roadClass = 3; f.edges[b].roadClass = 3
        }
        for i in f.edges.indices { f.edges[i].lenDm = UInt32(dist(f.nodes[f.edges[i].u], f.nodes[f.edges[i].v]) * 10) }
        if signalAtW { f.signals = [4] }
        let path = tmpPath("lefts-\(detour)-\(signalAtW)"); try f.write(path)
        var p = IntersectionParams(); p.minor_road_s_per_km = 0
        return try Engine(graphPath: path, intersectionParams: p)
    }
    func request(_ avoid: Bool?) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.9983, lon: -79.0), destination: Coordinate(lat: 36.0, lon: -79.0025))
        r.start_heading_deg = 0
        r.options = RouteOptions()
        r.options?.no_hard_lefts = avoid
        return r
    }
    func names(_ r: Route) -> [String] { r.maneuvers.map(\.street_name) }

    func testWithTheOptionOffNothingChanges() throws {
        let e = try engine()
        let a = try XCTUnwrap(e.route(request(nil)).route), b = try XCTUnwrap(e.route(request(false)).route)
        XCTAssertNil(a.lefts); XCTAssertNil(a.unlit_lefts); XCTAssertNil(b.lefts)
        _ = e.route(request(true))
        let c = try XCTUnwrap(e.route(request(nil)).route)
        XCTAssertEqual(a.edge_ids, c.edge_ids); XCTAssertEqual(a.duration_s, c.duration_s)
    }

    func testTheOptionTakesTheWayWithTheLightAndSaysWhatItCosts() throws {
        let e = try engine(), plain = try XCTUnwrap(e.route(request(nil)).route)
        XCTAssertFalse(names(plain).contains("Back"))
        let resp = e.route(request(true)), rs = try XCTUnwrap(resp.routes)
        XCTAssertEqual(rs.count, 2, "\(String(describing: resp.route?.lefts)) \(String(describing: resp.route?.unlit_lefts))")
        guard rs.count == 2 else { return }
        XCTAssertTrue(names(rs[0]).contains("Back"))
        XCTAssertEqual(rs[0].unlit_lefts?.count, 0)
        XCTAssertEqual(rs[1].edge_ids, plain.edge_ids)
        XCTAssertEqual(rs[1].duration_s, plain.duration_s, accuracy: 0.001)
        let left = try XCTUnwrap(rs[1].unlit_lefts?.first)
        XCTAssertEqual(left.road, "Big Road"); XCTAssertEqual(left.from_road, "South"); XCTAssertFalse(left.u_turn)
        XCTAssertEqual(rs[1].maneuvers[try XCTUnwrap(left.maneuver_index)].modifier?.contains("left"), true)
        let t = try XCTUnwrap(rs[0].lefts)
        XCTAssertEqual(t.chosen, "changed"); XCTAssertEqual(t.before, 1); XCTAssertEqual(t.after, 0)
        XCTAssertEqual(t.extra_s, rs[0].duration_s - plain.duration_s, accuracy: 0.001)  // the ordinary times: no search penalty in them
        XCTAssertEqual(t.added_s, t.extra_s, accuracy: 0.001)
        XCTAssertLessThan(t.extra_s, 120)
    }

    func testOverTheCapKeepsTheRouteAndNamesTheLeft() throws {
        let e = try engine(detour: 400_000)  // 400 s more: over the 3 min allowed on a trip this short
        let resp = e.route(request(true)), r = try XCTUnwrap(resp.route)
        XCTAssertEqual(r.lefts?.chosen, "unchanged"); XCTAssertEqual(r.lefts?.reason, "over_cap")
        XCTAssertEqual(r.unlit_lefts?.count, 1)
        XCTAssertEqual(r.lefts?.after, 1)
    }

    func testNoOtherWayWithoutAHardLeftSaysSo() throws {
        let e = try engine(signalAtW: false)  // the other way has its own hard left
        let r = try XCTUnwrap(e.route(request(true)).route)
        XCTAssertEqual(r.lefts?.reason, "no_better_route")
        XCTAssertEqual(r.unlit_lefts?.count, 1)
        XCTAssertFalse(names(r).contains("Back"))
    }

    func testARouteWithoutOneIsSearchedOnceAndKept() throws {
        let e = try engine()
        var req = request(true)
        req.destination = Coordinate(lat: 36.0, lon: -78.9985)  // a right turn at J
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertEqual(r.lefts?.reason, "none_on_route"); XCTAssertEqual(r.lefts?.before, 0)
        XCTAssertEqual(r.unlit_lefts?.count, 0)
    }

    func testStopsKeepTheOptionAndTrucksIgnoreIt() throws {
        let e = try engine()
        var req = request(true)
        req.waypoints = [Coordinate(lat: 36.0, lon: -79.0018)]
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertEqual(r.lefts?.chosen, "changed", "\(String(describing: r.lefts))")
        req.waypoints = nil
        req.vehicle = Vehicle(hgv: true)
        XCTAssertNil(e.route(req).route?.lefts)
    }

    func testBeginnerCalmAndTheOptionTogether() throws {
        let e = try engine()
        var req = request(true)
        req.options?.calm = true
        let resp = e.route(req), r = try XCTUnwrap(resp.route)
        XCTAssertEqual(r.unlit_lefts?.count, 0, "\(String(describing: r.lefts)) \(String(describing: r.tradeoff))")
        XCTAssertTrue(names(r).contains("Back"))
        XCTAssertNotNil(r.lefts)
    }
}
