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

    /// The vehicle-limit messages: a detour round an unnamed low bridge, and a destination-only road with no name.
    func testUnnamedRestrictionAndDestinationOnlyMessages() throws {
        let t = VehicleTests()
        var f = t.fx(attrRecord(height: 375), flags: 0x100)
        for i in [2, 3] { f.edges[i].name = "" }
        let e = try t.eng(f)
        let w = try XCTUnwrap(t.route(e, Vehicle(height_m: 3.96, hgv: true)).route?.warnings.first)
        XCTAssertEqual(w.message, "Avoids an unnamed road: 12 ft 4 in clearance, vehicle 13 ft 0 in")

        let a = VehicleAccessTests()
        var g = a.line(3, on: [1], attrRecord(access: 4))
        for i in [2, 3] { g.edges[i].name = "" }
        let r = try XCTUnwrap(a.go(try a.eng(g), 0, 2).route)
        XCTAssertTrue(r.warnings[0].message.hasSuffix("a destination-only road"), r.warnings[0].message)
        assertPlain(r.warnings.map(\.message))
    }
}
