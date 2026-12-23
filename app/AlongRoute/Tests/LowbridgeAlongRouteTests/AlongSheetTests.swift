import XCTest
import LowbridgeSearch
@testable import LowbridgeAlongRoute

/// NAV-25 (US-32): the along-route sheet's chips, rows, side of the road and insertion order.
final class AlongSheetTests: XCTestCase {
    func stop(_ id: Int, _ name: String, lat: Double = 36.0, lon: Double = -79.0, brand: String? = nil, min: Double = 2, along: Double = 5000,
              off: Double = 200, onRoute: Bool = false, cat: String? = "Gas station") -> AlongRouteStop {
        AlongRouteStop(id: id, osm: "n\(id)", name: name, category: "fuel", categoryLabel: cat, brand: brand, lat: lat, lon: lon, detour_min: min,
                       detour_real_min: min, distance_along_route_m: along, rejoin_along_route_m: along + 500, distance_from_route_m: off, on_route: onRoute)
    }

    func testCategoryChipsAreCanvasOrderAndKnownToSearch() {
        let ids = AlongSheetModel.categoryChips.map(\.id)
        XCTAssertEqual(Array(ids.prefix(4)), ["fuel", "coffee", "restaurant", "ev_charging"])  // Gas, Coffee, Food, EV
        for c in AlongSheetModel.categoryChips {
            XCTAssertNotNil(StopCategories.category(id: c.id), c.id)
            XCTAssertEqual(c.query, .category(c.id))
            XCTAssertFalse(c.isBrand)
        }
    }

    func testBrandChipsMostPlacesFirstAndExcludeCurrent() {
        let s = [stop(1, "Shell A", brand: "Shell"), stop(2, "Shell B", brand: "shell"), stop(3, "BP", brand: "BP"), stop(4, "Pump"), stop(5, "Exxon", brand: "Exxon"),
                 stop(6, "BP 2", brand: "BP"), stop(7, "Circle K", brand: "Circle K"), stop(8, "Wawa", brand: "Wawa")]
        let chips = AlongSheetModel.brandChips(in: s, max: 3)
        XCTAssertEqual(chips.map(\.label), ["BP", "Shell", "Circle K"])  // 2, 2, then ties by name
        XCTAssertTrue(chips.allSatisfy(\.isBrand))
        XCTAssertEqual(chips[0].query, .text("BP"))
        XCTAssertEqual(AlongSheetModel.brandChips(in: s, max: 9, except: "bp").map(\.label).contains("BP"), false)
        XCTAssertTrue(AlongSheetModel.brandChips(in: [stop(1, "x")]).isEmpty)
    }

    func testRowTextsAndAccessibility() {
        let r = AlongRow(stop(1, "Shell", brand: "Shell", min: 3.4, along: 6437), side: .right, rangeStartM: 1000)
        XCTAssertEqual(r.minutesText, "+3 min")
        XCTAssertEqual(r.detail, "Gas station · 4.0 mi ahead · on the right")  // brand equal to the name is not repeated
        XCTAssertEqual(r.absoluteAlongM, 7437)
        XCTAssertEqual(r.sideCaption, "on your right"); XCTAssertEqual(r.subtitle, "Gas station · 4.0 mi ahead")
        XCTAssertEqual(AlongSheetModel.icon(forCategory: "fuel"), "fuelpump.fill"); XCTAssertEqual(AlongSheetModel.icon(forCategory: nil), "mappin.circle.fill")
        let b = AlongRow(stop(2, "Travel Center", brand: "Pilot", along: 800, onRoute: true), side: .onRoute)
        XCTAssertEqual(b.minutesText, "on route")
        XCTAssertEqual(b.detail, "Gas station · Pilot · 0.5 mi ahead · on your route")
        XCTAssertTrue(b.accessibilityText.contains("on your route"))
        XCTAssertTrue(r.accessibilityText.contains("adds 3 min"))
        XCTAssertEqual(AlongRow.miles(60), "200 ft")
        XCTAssertEqual(AlongRow.miles(32187), "20 mi")
    }

    func testSideOfTheRoadGoingNorthAndSouth() {
        let north: [[Double]] = [[-79.0, 36.00], [-79.0, 36.01], [-79.0, 36.02]]  // [lon, lat], heading north
        XCTAssertEqual(RouteSide.side(lat: 36.01, lon: -78.998, route: north), .right)  // east of a northbound road
        XCTAssertEqual(RouteSide.side(lat: 36.01, lon: -79.002, route: north), .left)
        XCTAssertEqual(RouteSide.side(lat: 36.01, lon: -78.998, route: Array(north.reversed())), .left)  // the same place going south
        XCTAssertNil(RouteSide.side(lat: 36, lon: -79, route: [[-79, 36]]))
    }

    func testOnRouteAndVeryCloseStopsAreNotLeftOrRight() {
        let route: [[Double]] = [[-79.0, 36.00], [-79.0, 36.02]]
        XCTAssertEqual(RouteSide.side(of: stop(1, "a", onRoute: true), route: route), .onRoute)
        XCTAssertEqual(RouteSide.side(of: stop(2, "b", lat: 36.01, lon: -78.998, off: 5), route: route), .onRoute)
        XCTAssertEqual(RouteSide.side(of: stop(3, "c", lat: 36.01, lon: -78.998, off: 180), route: route), .right)
    }

    func testRowsKeepTheEngineOrder() {
        let route: [[Double]] = [[-79.0, 36.00], [-79.0, 36.02]]
        let rows = AlongSheetModel.rows([stop(5, "A", min: 1), stop(3, "B", lat: 36.01, lon: -79.002, min: 2)], route: route)
        XCTAssertEqual(rows.map(\.id), [5, 3])
        XCTAssertEqual(rows[1].side, .left)
    }

    func testInsertionIndexKeepsDrivingOrder() {
        XCTAssertEqual(StopInsertion.index(newAlongM: 5000, existingAlongM: []), 0)
        XCTAssertEqual(StopInsertion.index(newAlongM: 5000, existingAlongM: [2000, 9000, 15000]), 1)  // between the first and second stop
        XCTAssertEqual(StopInsertion.index(newAlongM: 100, existingAlongM: [2000, 9000]), 0)
        XCTAssertEqual(StopInsertion.index(newAlongM: 99000, existingAlongM: [2000, 9000]), 2)
        XCTAssertEqual(StopInsertion.index(newAlongM: 9000, existingAlongM: [9000]), 1)  // a tie goes after the existing stop
    }

    func testAlongMOnAStraightRoute() {
        let route: [[Double]] = [[-79.0, 36.00], [-79.0, 36.10]]  // ~11.06 km north
        let len = 0.1 * 110_574
        let m = StopInsertion.alongM(lat: 36.05, lon: -78.999, route: route, routeLengthM: len)
        XCTAssertEqual(m, len / 2, accuracy: 20)
        XCTAssertEqual(StopInsertion.alongM(lat: 35.9, lon: -79.0, route: route, routeLengthM: len), 0, accuracy: 1)
        XCTAssertEqual(StopInsertion.alongM(lat: 37, lon: -79.0, route: route, routeLengthM: len), len, accuracy: 1)
    }

    func testNothingText() {
        XCTAssertEqual(AlongSheetModel.nothingText(query: .category("fuel")), "No gas station within 10 minutes of your route")
        XCTAssertEqual(AlongSheetModel.nothingText(query: .text("Shell")), "No shell within 10 minutes of your route")
    }
}
