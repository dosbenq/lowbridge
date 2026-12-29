import Foundation
import XCTest
@testable import LowbridgeEngine

final class HighwayExitsTests: XCTestCase {
    func durham() throws -> (Engine, Route) {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression")
        let e = try Engine(graphPath: root.appendingPathComponent("durham.graph").path)
        // NC-147, then US-15/501 and I-85
        let req = RouteRequest(origin: Coordinate(lat: 35.999, lon: -78.912), destination: Coordinate(lat: 36.0211, lon: -78.9061))
        return (e, try XCTUnwrap(e.route(req).route))
    }

    func testExitsInDrivingOrderWithTheirNumbersAndSigns() throws {
        let (e, route) = try durham()
        let exits = e.highwayExits(route: route, fromM: 0, toM: route.distance_m)
        XCTAssertEqual(Array(exits.map(\.number).prefix(4)), ["4B", "5", "6", "7A"])
        XCTAssertEqual(exits[1].sign, "Trent Drive")
        XCTAssertEqual(exits.map(\.along_m), exits.map(\.along_m).sorted())
        XCTAssertTrue(exits.allSatisfy { $0.along_m > 0 && $0.along_m < route.distance_m })
    }

    func testWindow() throws {
        let (e, route) = try durham()
        let all = e.highwayExits(route: route, fromM: 0, toM: route.distance_m)
        let part = e.highwayExits(route: route, fromM: all[1].along_m, toM: all[2].along_m)
        XCTAssertEqual(part.map(\.number), ["5", "6"])
    }

    func testOnFreeway() throws {
        let (e, route) = try durham()
        let exits = e.highwayExits(route: route, fromM: 0, toM: route.distance_m)
        XCTAssertTrue(e.isOnFreeway(route: route, atM: exits[1].along_m - 20))
        XCTAssertFalse(e.isOnFreeway(route: route, atM: 0))
    }

    func testRouteJunction() throws {
        let (e, route) = try durham()
        XCTAssertEqual(e.routeJunctionM(route: route, atOrAfter: 0), 0)
        let j = e.routeJunctionM(route: route, atOrAfter: 1000)
        XCTAssertGreaterThanOrEqual(j, 1000)
        XCTAssertEqual(e.routeJunctionM(route: route, atOrAfter: j), j)
    }

    func testNumberSignAndServiceArea() {
        XCTAssertEqual(HighwayExit.firstNumber("1E;1"), "1E")
        XCTAssertEqual(HighwayExit.firstNumber(""), "")
        XCTAssertEqual(HighwayExit.signText(destination: "Raleigh;Cary", street: "x", ref: ""), "Raleigh, Cary")
        XCTAssertEqual(HighwayExit.signText(destination: "", street: "", ref: "I 40"), "I 40")
        XCTAssertTrue(HighwayExit.saysServiceArea(["Walt Whitman Service Area"]))
        XCTAssertTrue(HighwayExit.saysServiceArea(["", "Rest Area"]))
        XCTAssertFalse(HighwayExit.saysServiceArea(["Toll Plaza", "Weigh Station"]))
    }

    func testOneExitMappedTwiceIsListedOnce() {
        func x(_ m: Double, _ n: String, _ sign: String = "") -> HighwayExit {
            HighwayExit(along_m: m, number: n, sign: sign, isServiceArea: false, ramp: Coordinate(lat: 0, lon: 0))
        }
        let out = HighwayExit.merged([x(900, "12"), x(100, "12"), x(950, "13", "Cary"), x(3000, "12"), x(3200, ""), x(3400, "")])
        XCTAssertEqual(out.map(\.number), ["12", "13", "12", "", ""])
        XCTAssertEqual(out.map(\.along_m), [100, 950, 3000, 3200, 3400])
    }
}
