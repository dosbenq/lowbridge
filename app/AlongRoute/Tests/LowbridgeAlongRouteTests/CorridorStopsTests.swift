import XCTest
import LowbridgeEngine
import LowbridgeSearch
@testable import LowbridgeAlongRoute

/// PL-6: corridor stops by category, on the same Durham fixture as the search-along-route tests.
final class CorridorStopsTests: XCTestCase {
    let base = AlongRouteTests()

    /// Cafes, pumps (from the base fixture) plus a viewpoint, a museum and a picnic site beside the route.
    func fixture() throws -> (Engine, AlongRoute, Route, RouteRequest) {
        let (e, _, route, req, pois) = try base.setUp()
        var all = pois
        let near = pois.filter { $0.amenity == "cafe" && $0.id != 99 }
        all.append(.init(id: 200, name: "Vista", lat: near[1].lat, lon: near[1].lon, tourism: "viewpoint"))
        all.append(.init(id: 201, name: "History Museum", lat: near[4].lat, lon: near[4].lon, tourism: "museum"))
        all.append(.init(id: 202, name: "Picnic Spot", lat: near[7].lat, lon: near[7].lon, tourism: "picnic_site"))
        all.append(.init(id: 203, name: "Rest Toilets", lat: near[9].lat, lon: near[9].lon, amenity: "toilets"))
        return (e, AlongRoute(engine: e, index: try base.makeIndex(all)), route, req)
    }

    func testOrderedAlongTheRouteWithDetours() throws {
        let (_, finder, route, req) = try fixture()
        let r = try finder.corridorStops(route: route, category: "food", n: 8, maxDetourMin: 15, request: req)
        XCTAssertGreaterThan(r.stops.count, 3)
        let along = r.stops.map(\.distance_along_route_m)
        XCTAssertEqual(along, along.sorted())
        XCTAssertTrue(r.stops.allSatisfy { $0.detour_min >= 0 && $0.detour_real_min <= $0.detour_min && $0.category == "coffee" })
        XCTAssertFalse(r.stops.contains { $0.name.hasPrefix("Pump") || $0.name == "Far Cafe" })
    }

    /// The same stops as search-along-route: corridor stops are its best `n`, only listed in driving order.
    func testSameStopsAsSearchAlongRoute() throws {
        let (_, finder, route, req) = try fixture()
        let ranked = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 6, maxDetourMin: 15, request: req)
        let corridor = try finder.corridorStops(route: route, category: "coffee", n: 6, maxDetourMin: 15, request: req)
        XCTAssertEqual(Set(corridor.stops.map(\.id)), Set(ranked.stops.map(\.id)))
        XCTAssertEqual(corridor.stops.sorted { $0.id < $1.id }, ranked.stops.sorted { $0.id < $1.id })
        XCTAssertEqual(corridor.stops.map(\.distance_along_route_m), corridor.stops.map(\.distance_along_route_m).sorted())
    }

    /// Search-along-route is unchanged: the default order is by detour and the default call equals an explicit `.detour`.
    func testSearchAlongRouteDefaultOrderUnchanged() throws {
        let (_, finder, route, req) = try fixture()
        let a = try finder.stopsAlongRoute(route: route, query: .category("fuel"), n: 5, maxDetourMin: 15, request: req)
        let b = try finder.stopsAlongRoute(route: route, query: .category("fuel"), n: 5, maxDetourMin: 15, request: req, order: .detour)
        XCTAssertEqual(a.stops, b.stops)
        XCTAssertEqual(a.stops.map(\.detour_min), a.stops.map(\.detour_min).sorted())
    }

    func testRestAndAttractionCategories() throws {
        let (_, finder, route, req) = try fixture()
        let attr = try finder.corridorStops(route: route, category: "attraction", n: 10, maxDetourMin: 15, request: req)
        XCTAssertEqual(Set(attr.stops.map(\.name)), ["Vista", "History Museum"])
        XCTAssertTrue(attr.stops.allSatisfy { $0.category == "attraction" })
        let rest = try finder.corridorStops(route: route, category: "rest stop", n: 10, maxDetourMin: 15, request: req)
        XCTAssertEqual(Set(rest.stops.map(\.name)), ["Picnic Spot", "Rest Toilets"])
        let along = rest.stops.map(\.distance_along_route_m)
        XCTAssertEqual(along, along.sorted())
    }

    func testRangeAndErrors() throws {
        let (_, finder, route, req) = try fixture()
        XCTAssertThrowsError(try finder.corridorStops(route: route, category: "dinosaurs", request: req))
        XCTAssertThrowsError(try finder.corridorStops(route: route, category: "fuel", n: 0, request: req))
        let rest = try finder.corridorStops(route: route, category: "fuel", n: 20, maxDetourMin: 15, request: req, alongRangeM: 1500...route.distance_m)
        XCTAssertTrue(rest.stops.allSatisfy { $0.distance_along_route_m <= route.distance_m - 1500 + 1 })
    }

    func testGroupResolution() {
        XCTAssertEqual(CorridorGroup.resolve("food")?.categoryIds, ["restaurant", "coffee"])
        XCTAssertEqual(CorridorGroup.resolve("gas station")?.id, "fuel")
        XCTAssertEqual(CorridorGroup.resolve("Pharmacy")?.categoryIds, ["pharmacy"])
        XCTAssertEqual(CorridorGroup.resolve("lodging")?.categoryIds, ["hotel"])
        XCTAssertNil(CorridorGroup.resolve("dinosaurs"))
        for g in CorridorGroup.all { XCTAssertTrue(g.categoryIds.allSatisfy { StopCategories.category(id: $0) != nil }, g.id) }
    }
}
