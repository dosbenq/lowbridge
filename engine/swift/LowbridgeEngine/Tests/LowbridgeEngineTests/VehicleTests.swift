import Foundation
import XCTest
@testable import LowbridgeEngine

/// Fixture graph edges: grid() Row 0 is edges 0 (0->1), 1 (1->0), 2 (1->2), 3 (2->1); Col 1 northbound 1->4 is edge 16.
final class VehicleTests: XCTestCase {
    let tue730 = "2026-12-15T07:30:00-05:00"
    let o = Coordinate(lat: 35.99, lon: -78.8999), d = Coordinate(lat: 35.99, lon: -78.8981)  // Row 0, near nodes 0 and 2

    /// Grid where Row 0 between nodes 1 and 2 (edge 2, both directions) has attribute record 1.
    func fx(_ attr: Data, flags: UInt16, conds: [Data] = [], masks: [Data] = []) -> Fixture {
        var f = grid(); f.attrs.append(attr); f.conds = conds; f.weekMasks = masks
        for i in [2, 3] { f.edges[i].attr = 1; f.edges[i].flags = flags }
        return f
    }
    func eng(_ f: Fixture) throws -> Engine { let p = tmpPath("veh"); try f.write(p); return try Engine(graphPath: p) }
    func route(_ e: Engine, _ v: Vehicle? = nil, at t: String? = nil) -> RouteResponse {
        var r = RouteRequest(origin: o, destination: d); r.vehicle = v; r.departure_time = t ?? tue730; return e.route(r)
    }

    func testLowClearanceDetour() throws {
        let e = try eng(fx(attrRecord(height: 375), flags: 0x100))
        XCTAssertEqual(route(e).route?.duration_s ?? -1, 18, accuracy: 0.1)  // car and unspecified vehicle: straight along Row 0
        XCTAssertTrue(route(e).route!.warnings.isEmpty)
        XCTAssertEqual(route(e, Vehicle(height_m: 3.75)).route?.duration_s ?? -1, 18, accuracy: 0.1)  // equal to the limit fits
        let truck = route(e, Vehicle(height_m: 3.96, hgv: true))
        XCTAssertGreaterThan(truck.route?.duration_s ?? 0, 30)
        let w = try XCTUnwrap(truck.route?.warnings.first)
        XCTAssertEqual(w.code, "restriction_detour")
        XCTAssertEqual(w.message, "Avoids Row 0: 12 ft 4 in clearance, vehicle 13 ft 0 in")
    }

    func testWeightLimitAppliesToHgvOnly() throws {
        let e = try eng(fx(attrRecord(weightHgv: 300), flags: 0x100))
        XCTAssertEqual(route(e, Vehicle(weight_kg: 5000)).route?.duration_s ?? -1, 18, accuracy: 0.1)
        XCTAssertGreaterThan(route(e, Vehicle(weight_kg: 5000, hgv: true)).route?.duration_s ?? 0, 30)
        XCTAssertEqual(route(e, Vehicle(weight_kg: 2900, hgv: true)).route?.duration_s ?? -1, 18, accuracy: 0.1)
    }

    func testNoLegalRoute() throws {
        var f = Fixture()
        f.nodes = [(35.99, -78.90), (35.99, -78.899), (35.99, -78.898), (35.99, -78.897)]
        f.attrs.append(attrRecord(height: 375)); f.road(0, 1, 10_000, name: "A"); f.road(1, 2, 10_000, name: "B"); f.road(2, 3, 10_000, name: "C")
        for i in [2, 3] { f.edges[i].attr = 1; f.edges[i].flags = 0x100 }
        let e = try eng(f)
        var req = RouteRequest(origin: o, destination: Coordinate(lat: 35.99, lon: -78.8975)); req.departure_time = tue730
        func go(_ v: Vehicle?) -> RouteResponse { req.vehicle = v; return e.route(req) }
        XCTAssertEqual(go(nil).status, "ok")
        let err = try XCTUnwrap(go(Vehicle(height_m: 4.5)).error)
        XCTAssertEqual(err.code, "no_legal_route")
        XCTAssertEqual(err.blocking?.first?.limit, "maxheight")
        XCTAssertEqual(err.blocking?.first?.value ?? 0, 3.75, accuracy: 1e-9)
        XCTAssertEqual(err.blocking?.first?.vehicle_value ?? 0, 4.5, accuracy: 1e-9)
    }

    func testTimeConditionalBanUsesDepartureTime() throws {
        // access:conditional=no @ (Mo-Fr 07:00-09:00): quarter-hours 28..<36.
        let e = try eng(fx(attrRecord(condFirst: 0, condCount: 1), flags: 0x200, conds: [condRecord(key: 0, value: 0, weekMask: 0)], masks: [weekdayMask(28, 36)]))
        let ban = route(e, at: tue730)
        XCTAssertGreaterThan(ban.route?.duration_s ?? 0, 30)
        XCTAssertEqual(ban.route?.warnings.first?.message, "Avoids Row 0: closed to motor vehicles at this time")
        XCTAssertGreaterThan(route(e, at: "2026-12-15T12:30:00Z").route?.duration_s ?? 0, 30)  // same instant, other offset
        XCTAssertEqual(route(e, at: "2026-12-15T09:30:00-05:00").route?.duration_s ?? -1, 18, accuracy: 0.1)
        XCTAssertEqual(route(e, at: "2026-12-19T07:30:00-05:00").route?.duration_s ?? -1, 18, accuracy: 0.1)  // Saturday
    }

    func testUnparsedConditionalAlwaysApplies() throws {
        let e = try eng(fx(attrRecord(condFirst: 0, condCount: 1), flags: 0x200, conds: [condRecord(key: 1, parse: 1, value: 0)], masks: []))
        XCTAssertEqual(route(e, Vehicle()).route?.duration_s ?? -1, 18, accuracy: 0.1)  // hgv rule, car passes
        let t = route(e, Vehicle(hgv: true), at: "2026-12-19T03:00:00-05:00")
        XCTAssertGreaterThan(t.route?.duration_s ?? 0, 30)
        XCTAssertEqual(t.route?.warnings.first?.code, "conditional_assumed")
    }

    func testVehicleCondition() throws {
        // access:conditional=no @ (weight > 7.5 t)
        let e = try eng(fx(attrRecord(condFirst: 0, condCount: 1), flags: 0x200, conds: [condRecord(key: 0, vehicleCond: 1, value: 0, threshold: 750)]))
        XCTAssertEqual(route(e).route?.duration_s ?? -1, 18, accuracy: 0.1)
        XCTAssertEqual(route(e, Vehicle(weight_kg: 7000)).route?.duration_s ?? -1, 18, accuracy: 0.1)
        XCTAssertGreaterThan(route(e, Vehicle(weight_kg: 9000)).route?.duration_s ?? 0, 30)
    }

    /// LB-024: an hgv that omits a dimension must not pass a limit it cannot check.
    func testHgvMissingDimensionsAreAvoided() throws {
        // hgv:conditional=no @ (weight > 7.5 t), the case from the PR 43 review.
        let e = try eng(fx(attrRecord(condFirst: 0, condCount: 1), flags: 0x200, conds: [condRecord(key: 1, vehicleCond: 1, value: 0, threshold: 750)]))
        let silent = route(e, Vehicle(hgv: true))
        XCTAssertGreaterThan(silent.route?.duration_s ?? 0, 30)
        let w = try XCTUnwrap(silent.route?.warnings.first)
        XCTAssertEqual(w.code, "unverified_limits")
        XCTAssertEqual(w.message, "Avoids Row 0: no trucks at this time (weight_kg not given)")
        XCTAssertEqual(route(e, Vehicle(weight_kg: 7000, hgv: true)).route?.duration_s ?? -1, 18, accuracy: 0.1)  // verified under the threshold
        XCTAssertEqual(route(e, Vehicle(weight_kg: 9000, hgv: true)).route?.warnings.first?.code, "restriction_detour")
        XCTAssertEqual(route(e, Vehicle(height_m: 3, weight_kg: 5000)).route?.duration_s ?? -1, 18, accuracy: 0.1)  // not hgv: unchanged
    }

    func testHgvMissingHeightOnPostedLimit() throws {
        let e = try eng(fx(attrRecord(height: 375), flags: 0x100))
        let w = try XCTUnwrap(route(e, Vehicle(weight_kg: 9000, hgv: true)).route?.warnings.first)
        XCTAssertEqual(w.code, "unverified_limits")
        XCTAssertEqual(w.message, "Avoids Row 0: 12 ft 4 in clearance, vehicle height_m not given")
        XCTAssertEqual(route(e, Vehicle(height_m: 3.5, weight_kg: 9000, hgv: true)).route?.duration_s ?? -1, 18, accuracy: 0.1)
        XCTAssertEqual(route(e, Vehicle(weight_kg: 9000)).route?.duration_s ?? -1, 18, accuracy: 0.1)  // not hgv
    }

    func testConditionalTurnBan() throws {
        var f = grid()
        f.edges[12].w = 15_000
        f.restrictions = [[0, 16]]  // no turn 0->1->4, Mo-Fr 07:00-09:00
        f.conds = [condRecord(weekMask: 0)]; f.weekMasks = [weekdayMask(28, 36)]; f.restrCond = [0: 0]
        let g = try loadFx(f), r = Router(graph: g)
        func cost(_ t: String, _ v: Vehicle? = nil) -> Int64? {
            var o = SearchOptions(); o.inactiveRestrictions = VehicleFilter(g, v, at: ISO8601DateFormatter().date(from: t)!).inactiveRestrictions()
            return r.route(from: 0, to: 4, o)?.costMs
        }
        XCTAssertEqual(cost(tue730), 25_000)
        XCTAssertEqual(cost("2026-12-15T10:00:00-05:00"), 20_000)
        XCTAssertEqual(cost("2026-12-19T07:30:00-05:00"), 20_000)
        f.exceptHgv = [0]  // `except=hgv`: trucks are exempt even inside the window
        let g2 = try loadFx(f), r2 = Router(graph: g2)
        func cost2(_ v: Vehicle?) -> Int64? {
            var o = SearchOptions(); o.hgv = v?.hgv ?? false
            o.inactiveRestrictions = VehicleFilter(g2, v, at: ISO8601DateFormatter().date(from: tue730)!).inactiveRestrictions()
            return r2.route(from: 0, to: 4, o)?.costMs
        }
        XCTAssertEqual(cost2(nil), 25_000)
        XCTAssertEqual(cost2(Vehicle(hgv: true)), 20_000)
    }

    /// Real North Carolina graph (data/m1, git-ignored); skipped when absent.
    func testGregsonStreetClearance() throws {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let path = ProcessInfo.processInfo.environment["LB_NC_GRAPH"] ?? root.appendingPathComponent("data/m1/north-carolina.graph").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no NC graph at \(path)")
        let e = try Engine(graphPath: path); e.prepare()
        let g = e.graph
        let gregson = try XCTUnwrap((0..<g.edgeCount).first { g.wayId($0) == 165260269 })
        XCTAssertEqual(g.ld(g.rec(7, Int(g.ld(g.rec(4, gregson, 32, 16), UInt32.self)), 32, 0), UInt16.self), 375)  // maxheight_cm
        // From an edge that enters Gregson's start to one that leaves its end, via Gregson when nothing stops it.
        func mid(_ k: Int) -> Coordinate { let a = g.coord(node: g.source(k)), b = g.coord(node: g.target(k)); return Coordinate(lat: (a.lat + b.lat) / 2, lon: (a.lon + b.lon) / 2) }
        let ins = (Int(g.revFirst[g.source(gregson)])..<Int(g.revFirst[g.source(gregson) + 1])).map { Int(g.revEdge[$0]) }
        let (a, b) = try XCTUnwrap(ins.flatMap { a in g.outEdges(g.target(gregson)).map { (a, $0) } }.first { a, b in
            Router(graph: g).route(from: g.source(a), to: g.target(b))?.edges.contains(gregson) ?? false })
        func go(_ v: Vehicle?) -> Route? {
            var r = RouteRequest(origin: mid(a), destination: mid(b)); r.vehicle = v; r.departure_time = tue730
            return e.route(r).route
        }
        let car = try XCTUnwrap(go(nil)), low = try XCTUnwrap(go(Vehicle(height_m: 3.7))), truck = try XCTUnwrap(go(Vehicle(height_m: 3.96, hgv: true)))
        XCTAssertTrue(car.maneuvers.contains { $0.street_name == "South Gregson Street" })
        XCTAssertEqual(low.duration_s, car.duration_s)
        XCTAssertFalse(truck.maneuvers.contains { $0.street_name == "South Gregson Street" })
        XCTAssertGreaterThan(truck.duration_s, car.duration_s)
        let w = try XCTUnwrap(truck.warnings.first)
        XCTAssertEqual(w.osm_way_id, 165260269)
        XCTAssertEqual(w.message, "Avoids South Gregson Street: 12 ft 4 in clearance, vehicle 13 ft 0 in")
    }
}
