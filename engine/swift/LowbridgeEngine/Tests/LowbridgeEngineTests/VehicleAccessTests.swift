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

    /// A line of 1 km two-way roads named A, B, C, ... ; `attr` is attribute record 1, on the roads `on`. `west`, `east`: a 45 km dead-end
    /// road at that end, so that it is not a small closed-in area.
    func line(_ n: Int, on: [Int], _ attr: Data, west: Bool = false, east: Bool = false) -> Fixture {
        var f = Fixture()
        f.nodes = (0...n).map { (35.99, -78.90 + 0.001 * Double($0)) }
        f.attrs.append(attr)
        for i in 0..<n { f.road(i, i + 1, 10_000, name: String(UnicodeScalar(UInt8(65 + i)))) }
        for i in on { for e in [2 * i, 2 * i + 1] { f.edges[e].attr = 1; f.edges[e].flags = 0x100; f.edges[e].way = UInt64(100 + i) } }
        f.nodes += [(35.98, -78.90), (35.98, -78.90 + 0.001 * Double(n))]
        if west { f.road(0, n + 1, 450_000, name: "West") }
        if east { f.road(n, n + 2, 450_000, name: "East") }
        return f
    }
    func at(_ road: Int) -> Coordinate { Coordinate(lat: 35.99, lon: -78.90 + 0.001 * (Double(road) + 0.5)) }  // the middle of road i
    func go(_ e: Engine, _ a: Int, _ b: Int, _ v: Vehicle? = nil) -> RouteResponse {
        var r = RouteRequest(origin: at(a), destination: at(b)); r.vehicle = v; r.departure_time = tue730; return e.route(r)
    }

    func testDestinationOnlyNoThroughRoute() throws {
        let e = try eng(line(3, on: [1], attrRecord(access: 4), west: true, east: true))
        for (a, b) in [(0, 2), (2, 0)] {
            let err = try XCTUnwrap(go(e, a, b).error)
            XCTAssertEqual(err.code, "no_legal_route")
            XCTAssertEqual(err.message, "every route passes through a destination-only road")
        }
        XCTAssertEqual(go(e, 0, 1).status, "ok")  // destination on B itself
    }

    /// #341: the origin (or destination) is on an ordinary street whose only way out is a destination-only road.
    func testEndClosedInByDestinationOnlyRoads() throws {
        let e = try eng(line(3, on: [1], attrRecord(access: 4)))
        for (a, b) in [(0, 2), (2, 0)] {
            let r = try XCTUnwrap(go(e, a, b).route)
            XCTAssertEqual(r.distance_m, 2000, accuracy: 1)
            XCTAssertEqual(Set(r.warnings.map(\.code)), ["destination_only"])
            XCTAssertEqual(Set(r.warnings.map(\.osm_way_id)), [101])
            XCTAssertTrue(r.warnings[0].message.hasSuffix("a destination-only road, B"))
        }
    }

    /// Cells: an area that runs off the loaded roads is not known to be closed in, so nothing opens (the cell router then loads more).
    func testAnEndAtTheEdgeOfWhatIsLoadedIsNotClosedIn() throws {
        let e = try eng(line(3, on: [1], attrRecord(access: 4), east: true))
        XCTAssertEqual(go(e, 0, 2).status, "ok")
        e.partlyLoaded = PartlyLoaded(localNodes: 6, frontier: [5])  // a road leaves the loaded cells, but not from the origin's area
        XCTAssertEqual(go(e, 0, 2).status, "ok")
        e.partlyLoaded = PartlyLoaded(localNodes: 6, frontier: [0])  // from the origin's area
        XCTAssertEqual(go(e, 0, 2).error?.code, "no_legal_route")
        e.partlyLoaded = PartlyLoaded(localNodes: 0, frontier: [])  // known from highway-level cells only
        XCTAssertEqual(go(e, 0, 2).error?.code, "no_legal_route")
    }

    func testClosedInEndBehindTwoDestinationOnlyRoads() throws {
        XCTAssertEqual(go(try eng(line(5, on: [1, 3], attrRecord(access: 4))), 0, 4).status, "ok")  // A, B only for destinations, C, D likewise, E
    }

    func testClosedInEndNeverOpensAVehicleLimit() throws {
        // B is destination-only and has a 3.75 m limit: a car may leave over it, a 4.5 m truck may not.
        let e = try eng(line(3, on: [1], attrRecord(height: 375, access: 4)))
        XCTAssertEqual(go(e, 0, 2).status, "ok")
        XCTAssertEqual(go(e, 0, 2, Vehicle(height_m: 3.5)).status, "ok")
        let err = try XCTUnwrap(go(e, 0, 2, Vehicle(height_m: 4.5)).error)
        XCTAssertEqual(err.code, "no_legal_route")
        XCTAssertEqual(err.blocking?.map(\.limit), ["maxheight"])
    }

    /// #340: a posted `maxweight:hgv=5 st` (453 units of 10 kg) stays closed to a 36 t truck, and the error says which end it closes in.
    func testNoLegalRouteNamesTheLimitAndTheEnd() throws {
        let t = Vehicle(height_m: 4.11, width_m: 2.59, length_m: 21.9, weight_kg: 36_287, hgv: true), f = line(3, on: [1], attrRecord(weightHgv: 453))
        let err = try XCTUnwrap(go(try eng(f), 0, 2, t).error)
        XCTAssertEqual(err.code, "no_legal_route")
        XCTAssertEqual(err.message, "every route breaks this vehicle's limits; the origin can only be left over B: 4.5 t weight limit, vehicle 36.3 t; "
                       + "the destination can only be reached over B: 4.5 t weight limit, vehicle 36.3 t")
        XCTAssertEqual(err.blocking?.map(\.osm_way_id), [101])
        XCTAssertNotNil(err.blocking?.first?.location)
        let far = try XCTUnwrap(go(try eng(line(3, on: [1], attrRecord(weightHgv: 453), west: true, east: true)), 0, 2, t).error)
        XCTAssertEqual(far.message, "every route breaks this vehicle's limits; the first on the way is B: 4.5 t weight limit, vehicle 36.3 t")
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
