import Foundation
import XCTest
@testable import LowbridgeEngine

/// LB-025: axle-count conditions, destination-only access, conditional_window. Fixture edges: grid() Row 0 is
/// edges 0 (0->1), 1 (1->0), 2 (1->2), 3 (2->1); Col 2 is nodes 2-5.
final class VehicleAccessTests: XCTestCase {
    let tue730 = "2026-12-15T07:30:00-05:00"
    let o = Coordinate(lat: 35.99, lon: -78.8999), d = Coordinate(lat: 35.99, lon: -78.8981)  // Row 0, near nodes 0 and 2
    let far = Coordinate(lat: 35.9905, lon: -78.8980)  // on Col 2, beyond node 2

    func fx(_ attr: Data, flags: UInt16, edges: [Int] = [2, 3], fast: Bool = false, conds: [Data] = [], masks: [Data] = []) -> Fixture {
        var f = grid(); f.attrs.append(attr); f.conds = conds; f.weekMasks = masks
        for i in edges { f.edges[i].attr = 1; f.edges[i].flags = flags }
        if fast { for i in [2, 3] { f.edges[i].w = 1000 } }  // Row 0 between nodes 1 and 2 is the clear shortcut
        return f
    }
    func eng(_ f: Fixture) throws -> Engine { let p = tmpPath("acc"); try f.write(p); return try Engine(graphPath: p) }
    func route(_ e: Engine, _ v: Vehicle? = nil, to dest: Coordinate? = nil, at t: String? = nil) -> RouteResponse {
        var r = RouteRequest(origin: o, destination: dest ?? d); r.vehicle = v; r.departure_time = t ?? tue730; return e.route(r)
    }
    func secs(_ r: RouteResponse) -> Double { r.route?.duration_s ?? -1 }

    // MARK: axle counts

    func testAxleCountCondition() throws {
        // maxweight:conditional=3 @ (axles>3)
        let e = try eng(fx(attrRecord(condFirst: 0, condCount: 1), flags: 0x200, conds: [condRecord(key: 3, vehicleCond: 5, value: 300, threshold: 3)]))
        XCTAssertEqual(secs(route(e)), 18, accuracy: 0.1)  // a car is not checked
        XCTAssertEqual(secs(route(e, Vehicle(weight_kg: 5000, axles: 3))), 18, accuracy: 0.1)
        XCTAssertGreaterThan(secs(route(e, Vehicle(weight_kg: 5000, axles: 4))), 30)
        XCTAssertEqual(secs(route(e, Vehicle(weight_kg: 2500, axles: 4))), 18, accuracy: 0.1)  // under the limit anyway
    }

    func testMissingAxleCountIsCautious() throws {
        let e = try eng(fx(attrRecord(condFirst: 0, condCount: 1), flags: 0x200, conds: [condRecord(key: 3, vehicleCond: 5, value: 300, threshold: 3)]))
        XCTAssertEqual(secs(route(e, Vehicle(weight_kg: 5000))), 18, accuracy: 0.1)  // not an hgv: not checked (LB-024)
        let r = route(e, Vehicle(weight_kg: 5000, hgv: true))  // hgv, axles omitted: assumed to exceed
        XCTAssertGreaterThan(secs(r), 30)
        XCTAssertEqual(r.route?.warnings.first?.code, "unverified_limits")
        XCTAssertTrue(r.route!.warnings[0].message.hasSuffix("(axles not given)"))
    }

    // MARK: destination-only

    func testDestinationOnlyAtTheEnds() throws {
        let e = try eng(fx(attrRecord(access: 4), flags: 0x100, fast: true))  // access=destination on Row 0, nodes 1-2
        let free = secs(route(try eng({ var f = grid(); for i in [2, 3] { f.edges[i].w = 1000 }; return f }()), to: far))
        let thru = route(e, to: far)
        XCTAssertGreaterThan(secs(thru), free + 5)  // cannot cut through
        XCTAssertTrue(thru.route!.warnings.isEmpty)
        let end = route(e)  // destination on the destination-only road: allowed, with a warning
        XCTAssertEqual(secs(end), 9.9, accuracy: 0.1)  // the fast road itself
        XCTAssertEqual(end.route?.warnings.map(\.code), ["destination_only"])
    }

    func testDestinationOnlyStartAndWholeSegment() throws {
        let e = try eng(fx(attrRecord(access: 4), flags: 0x100, edges: [0, 1, 2, 3], fast: true))  // all of Row 0 is one destination-only road
        XCTAssertEqual(secs(route(e)), 9.9, accuracy: 0.1)  // the whole route is on the road
        XCTAssertEqual(route(e).route?.warnings.map(\.code), ["destination_only", "destination_only"])
        XCTAssertLessThan(secs(route(e, to: far)), 30)  // starts inside the segment, leaves it, and continues
        // Reverse trip: from a point on the destination-only edge out to the rest of the city.
        var r = RouteRequest(origin: d, destination: Coordinate(lat: 35.9915, lon: -78.8999)); r.departure_time = tue730
        XCTAssertEqual(e.route(r).status, "ok")
    }

    func testDestinationOnlyForHgvOnly() throws {
        let e = try eng(fx(attrRecord(access: 2), flags: 0x100, fast: true))  // hgv=destination
        let car = secs(route(e, to: far))
        XCTAssertGreaterThan(secs(route(e, Vehicle(hgv: true), to: far)), car + 5)
        XCTAssertEqual(secs(route(e, Vehicle(hgv: false), to: far)), car, accuracy: 0.01)
    }

    func testDestinationOnlyNoThroughRoute() throws {
        var f = Fixture()
        f.nodes = [(35.99, -78.90), (35.99, -78.899), (35.99, -78.898), (35.99, -78.897)]
        f.attrs.append(attrRecord(access: 4)); f.road(0, 1, 10_000, name: "A"); f.road(1, 2, 10_000, name: "B"); f.road(2, 3, 10_000, name: "C")
        for i in [2, 3] { f.edges[i].attr = 1; f.edges[i].flags = 0x100 }
        let e = try eng(f)
        let err = try XCTUnwrap(route(e, to: Coordinate(lat: 35.99, lon: -78.8975)).error)
        XCTAssertEqual(err.code, "no_legal_route")
        XCTAssertEqual(route(e, to: Coordinate(lat: 35.99, lon: -78.8985)).status, "ok")  // destination on B itself
    }

    // MARK: conditional_window

    func windowEngine() throws -> Engine {  // access:conditional=no @ (Mo-Fr 07:00-09:00) on Row 0, nodes 1-2
        try eng(fx(attrRecord(condFirst: 0, condCount: 1), flags: 0x200, conds: [condRecord(key: 0, value: 0, weekMask: 0)], masks: [weekdayMask(28, 36)]))
    }

    func testWindowStartsSoon() throws {
        let e = try windowEngine()
        let r = route(e, at: "2026-12-15T06:30:00-05:00")
        XCTAssertEqual(secs(r), 18, accuracy: 0.1)  // not yet closed, so the direct road is used
        let w = try XCTUnwrap(r.route?.warnings.first)
        XCTAssertEqual(w.code, "conditional_window")
        XCTAssertTrue(w.message.hasPrefix("Row 0: restriction starts within 30 min"))
        XCTAssertEqual(w.osm_way_id, e.graph.wayId(Int(try XCTUnwrap((0..<e.graph.edgeCount).first { e.graph.flags($0) & 512 != 0 }))))
        XCTAssertEqual(route(e, at: "2026-12-15T06:00:00-05:00").route?.warnings.first?.code, "conditional_window")  // exactly 60 min
        XCTAssertTrue(route(e, at: "2026-12-15T05:45:00-05:00").route!.warnings.isEmpty)  // 75 min away
        XCTAssertTrue(route(e, at: "2026-12-15T09:30:00-05:00").route!.warnings.isEmpty)  // already over
        XCTAssertTrue(route(e, at: "2026-12-19T06:30:00-05:00").route!.warnings.isEmpty)  // Saturday: no rule
        // Inside the window the road is closed, the route avoids it and has nothing to warn about.
        XCTAssertEqual(route(e, at: tue730).route?.warnings.map(\.code), ["restriction_detour"])
    }

    func testWindowEndsAndLongTrips() throws {
        let e = try windowEngine(), f = e.graph
        let id = try XCTUnwrap((0..<f.edgeCount).first { f.flags($0) & 512 != 0 })
        let vf = { (t: String) in VehicleFilter(f, nil, at: ISO8601DateFormatter().date(from: t)!) }
        func warn(_ t: String, _ dur: Double) -> [String] {
            vf(t).windowWarnings([id], departure: ISO8601DateFormatter().date(from: t)!, durationS: dur).map(\.message)
        }
        XCTAssertEqual(warn("2026-12-15T08:45:00-05:00", 0).count, 1)  // closed now, opens within 15 min
        XCTAssertTrue(warn("2026-12-15T08:45:00-05:00", 0)[0].contains("ends within 15 min"))
        XCTAssertTrue(warn("2026-12-15T05:00:00-05:00", 0).isEmpty)
        XCTAssertEqual(warn("2026-12-15T05:00:00-05:00", 2 * 3600).count, 1)  // a 2 h trip reaches 07:00
    }
}
