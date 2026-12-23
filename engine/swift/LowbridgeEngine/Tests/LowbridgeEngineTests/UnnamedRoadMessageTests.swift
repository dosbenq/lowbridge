import XCTest
@testable import LowbridgeEngine

/// NAV-12b: a road with no name or ref is "an unnamed road" in warnings and errors, never "way 7925378".
final class UnnamedRoadMessageTests: XCTestCase {
    // As AvoidTests: a fast road 2 -> 3 with the given flags, here with no name, next to a slow way round.
    func engine(flags: UInt16, roadClass: UInt8 = 6, detour: Bool) throws -> Engine {
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.945, -78.90), (35.90, -78.899), (35.945, -78.899)]
        f.edge(2, 3, 100_000, name: "", flags: flags, roadClass: roadClass)
        if detour { f.road(0, 1, 300_000, name: "Slow Road"); f.road(2, 0, 1_000); f.road(3, 1, 1_000) }
        let p = tmpPath("unnamed"); try f.write(p); return try Engine(graphPath: p)
    }
    func request(_ o: RouteOptions?) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.90, lon: -78.899), destination: Coordinate(lat: 35.945, lon: -78.899)); r.options = o; return r
    }
    func assertPlain(_ messages: [String], file: StaticString = #filePath, line: UInt = #line) {
        for m in messages { XCTAssertFalse(m.contains("way "), "raw way id in: \(m)", file: file, line: line); XCTAssertNil(m.range(of: #"\d{5,}"#, options: .regularExpression), "number in: \(m)", file: file, line: line) }
    }

    func testUnnamedTollRoadIsStillUsed() throws {
        let r = try XCTUnwrap(engine(flags: EdgeFlag.toll, detour: false).route(request(RouteOptions(avoid_tolls: true))).route)
        XCTAssertEqual(r.warnings.map(\.message), ["Could not avoid an unnamed toll road"])
        assertPlain(r.warnings.map(\.message))
    }

    func testUnnamedTollRoadOnARouteThatDoesNotAvoid() throws {
        let r = try XCTUnwrap(engine(flags: EdgeFlag.toll, detour: true).route(request(nil)).route)
        XCTAssertEqual(r.warnings.filter { $0.code == "toll_road" }.map(\.message), ["This route uses an unnamed toll road"])
    }

    func testUnnamedFerryAndHighway() throws {
        let f = try XCTUnwrap(engine(flags: EdgeFlag.ferry, detour: false).route(request(RouteOptions(avoid_ferries: true))).route)
        XCTAssertEqual(f.warnings.map(\.message), ["Could not avoid an unnamed ferry"])
        let h = try XCTUnwrap(engine(flags: 0, roadClass: 0, detour: false).route(request(RouteOptions(avoid_highways: true))).route)
        XCTAssertEqual(h.warnings.map(\.message), ["Could not avoid an unnamed highway"])
    }

    func testNamedRoadsAreUnchanged() throws {
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.945, -78.90), (35.90, -78.899), (35.945, -78.899)]
        f.edge(2, 3, 100_000, name: "NC 540", flags: EdgeFlag.toll)
        let p = tmpPath("named"); try f.write(p)
        let r = try XCTUnwrap(Engine(graphPath: p).route(request(RouteOptions(avoid_tolls: true))).route)
        XCTAssertEqual(r.warnings.map(\.message), ["Could not avoid the toll road NC 540"])
    }

    // Linux XCTest cannot make a test class by hand, so the two fixtures of VehicleTests and VehicleAccessTests are written out here.
    let tue730 = "2026-12-15T07:30:00-05:00"
    func eng(_ f: Fixture) throws -> Engine { let p = tmpPath("unnamed2"); try f.write(p); return try Engine(graphPath: p) }

    /// The vehicle-limit messages: a detour round an unnamed low bridge, and a destination-only road with no name.
    func testUnnamedRestrictionAndDestinationOnlyMessages() throws {
        var f = grid(); f.attrs.append(attrRecord(height: 375))
        for i in [2, 3] { f.edges[i].attr = 1; f.edges[i].flags = 0x100; f.edges[i].name = "" }
        var q = RouteRequest(origin: Coordinate(lat: 35.99, lon: -78.8999), destination: Coordinate(lat: 35.99, lon: -78.8981))
        q.vehicle = Vehicle(height_m: 3.96, hgv: true); q.departure_time = tue730
        let w = try XCTUnwrap(try eng(f).route(q).route?.warnings.first)
        XCTAssertEqual(w.message, "Avoids an unnamed road: 12 ft 4 in clearance, vehicle 13 ft 0 in")

        // three 1 km roads A, B, C; B (edges 2, 3) is destination-only and has no name
        var g = Fixture()
        g.nodes = (0...3).map { (35.99, -78.90 + 0.001 * Double($0)) }
        g.attrs.append(attrRecord(access: 4))
        for i in 0..<3 { g.road(i, i + 1, 10_000, name: String(UnicodeScalar(UInt8(65 + i)))) }
        for e in [2, 3] { g.edges[e].attr = 1; g.edges[e].flags = 0x100; g.edges[e].way = 101; g.edges[e].name = "" }
        func at(_ r: Int) -> Coordinate { Coordinate(lat: 35.99, lon: -78.90 + 0.001 * (Double(r) + 0.5)) }
        var r2 = RouteRequest(origin: at(0), destination: at(2)); r2.departure_time = tue730
        let r = try XCTUnwrap(try eng(g).route(r2).route)
        XCTAssertTrue(r.warnings[0].message.hasSuffix("a destination-only road"), r.warnings[0].message)
        assertPlain(r.warnings.map(\.message))
    }
}
