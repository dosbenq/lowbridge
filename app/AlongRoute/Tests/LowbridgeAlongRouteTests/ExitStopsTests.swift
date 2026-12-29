import XCTest
import LowbridgeEngine
import LowbridgeSearch
@testable import LowbridgeAlongRoute

/// Stops at the next exits (docs/interfaces/exit_stops.md), on NC-147 in the committed Durham graph.
final class ExitStopsTests: XCTestCase {
    typealias Poi = AlongRouteTests.Poi

    func route() throws -> (Engine, Route, RouteRequest, [HighwayExit]) {
        let e = try Engine(graphPath: AlongRouteTests.graph)
        let req = RouteRequest(origin: .init(lat: 35.999, lon: -78.912), destination: .init(lat: 36.0211, lon: -78.9061))
        let r = try XCTUnwrap(e.route(req).route)
        return (e, r, req, e.highwayExits(route: r, fromM: 0, toM: r.distance_m))
    }

    func finder(_ e: Engine, _ pois: [Poi]) throws -> AlongRoute { AlongRoute(engine: e, index: try AlongRouteTests().makeIndex(pois)) }

    func testStopsAreListedAtTheExitThatReachesThem() throws {
        let (e, r, req, exits) = try route()
        let five = try XCTUnwrap(exits.first { $0.number == "5" }), six = try XCTUnwrap(exits.first { $0.number == "6" })
        let pois = [Poi(id: 1, name: "Ramp Gas", lat: five.ramp.lat, lon: five.ramp.lon, amenity: "fuel"),
                    Poi(id: 2, name: "Ramp Diner", lat: six.ramp.lat, lon: six.ramp.lon, amenity: "restaurant"),
                    Poi(id: 3, name: "Far Gas", lat: five.ramp.lat + 0.3, lon: five.ramp.lon, amenity: "fuel")]
        let found = try finder(e, pois).exitStops(route: r, fromM: 0, request: req)
        let gas = try XCTUnwrap(found.first { $0.places.contains { $0.name == "Ramp Gas" } })
        XCTAssertEqual(gas.title, "Exit 5")
        let food = try XCTUnwrap(found.first { $0.places.contains { $0.name == "Ramp Diner" } })
        XCTAssertEqual(food.title, "Exit 6")
        XCTAssertFalse(found.flatMap(\.places).contains { $0.name == "Far Gas" })
        XCTAssertEqual(found.map(\.exit.along_m), found.map(\.exit.along_m).sorted())
        XCTAssertEqual(gas.places.first { $0.kind == .fuel }?.row.absoluteAlongM ?? 0, five.along_m, accuracy: 150)
    }

    /// A public toilet off a numbered exit is not a freeway rest area.
    func testToiletOffANumberedExitIsNotARestArea() throws {
        let (e, r, req, exits) = try route()
        let five = try XCTUnwrap(exits.first { $0.number == "5" })
        let pois = [Poi(id: 1, name: "Park Toilets", lat: five.ramp.lat, lon: five.ramp.lon, amenity: "toilets")]
        XCTAssertTrue(try finder(e, pois).exitStops(route: r, fromM: 0, request: req).isEmpty)
    }

    /// An exit about to be passed is not offered, neither by the search nor by a list already on screen.
    func testExitsBehindOrTooCloseAreLeftOut() throws {
        let (e, r, req, exits) = try route()
        let five = try XCTUnwrap(exits.first { $0.number == "5" })
        let pois = [Poi(id: 1, name: "Ramp Gas", lat: five.ramp.lat, lon: five.ramp.lon, amenity: "fuel")]
        let search = try finder(e, pois)
        let found = try search.exitStops(route: r, fromM: 0, request: req)
        XCTAssertFalse(found.isEmpty)
        XCTAssertFalse(try search.exitStops(route: r, fromM: five.along_m - 500, request: req).contains { $0.title == "Exit 5" })
        XCTAssertEqual(ExitStops.ahead(found, doneM: 0), found)
        XCTAssertTrue(ExitStops.ahead(found, doneM: found.last!.exit.along_m - 200).isEmpty)
    }

    func testTiming() {
        let steps: [(distance_m: Double, duration_s: Double)] = [(1000, 100), (0, 0), (4000, 160)]
        XCTAssertEqual(ExitTiming.seconds(steps, fromM: 0, toM: 5000), 260, accuracy: 0.001)
        XCTAssertEqual(ExitTiming.seconds(steps, fromM: 500, toM: 2000), 90, accuracy: 0.001)
        XCTAssertEqual(ExitTiming.seconds(steps, fromM: 3000, toM: 1000), 0)
        XCTAssertEqual(ExitTiming.text(seconds: 10), "1 min")
        XCTAssertEqual(ExitTiming.text(seconds: 250), "4 min")
        XCTAssertEqual(ExitTiming.text(seconds: 3900), "1 h 5 min")
    }
}
