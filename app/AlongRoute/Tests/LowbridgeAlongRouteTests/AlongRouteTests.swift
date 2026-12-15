import SQLite3
import XCTest
import LowbridgeEngine
import LowbridgeSearch
@testable import LowbridgeAlongRoute

/// LB-063: stops along a route on the committed Durham graph, with a small search index written by the test.
final class AlongRouteTests: XCTestCase {
    static let graph = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../tests/regression/durham.graph").standardized.path
    typealias C = LowbridgeEngine.Coordinate

    struct Poi { var id: Int, name: String, lat: Double, lon: Double, amenity = "", brand = "" }

    /// A route of a few km across Durham, and an index with POIs placed on graph nodes within 1.5 km of it (plus one far away).
    func setUp(file: StaticString = #filePath) throws -> (Engine, SearchIndex, Route, RouteRequest, [Poi]) {
        let e = try Engine(graphPath: Self.graph)
        let g = e.graph
        var far = (k: 0, d: 0.0)
        for k in stride(from: 0, to: g.nodeCount, by: max(g.nodeCount / 60, 1)) {
            let a = g.coord(node: 0), b = g.coord(node: k), d = ((a.lat - b.lat) * 110_574) * ((a.lat - b.lat) * 110_574) + ((a.lon - b.lon) * 91_000) * ((a.lon - b.lon) * 91_000)
            if d > far.d { far = (k, d) }
        }
        let o = g.coord(node: 0), d = g.coord(node: far.k)
        let req = RouteRequest(origin: C(lat: o.lat, lon: o.lon), destination: C(lat: d.lat, lon: d.lon))
        let route = try XCTUnwrap(e.route(req).route)
        XCTAssertGreaterThan(route.distance_m, 3000)
        let line = route.geometry.coordinates
        func near(_ n: Int) -> Double {
            let c = g.coord(node: n)
            return line.map { (($0[1] - c.lat) * 110_574) * (($0[1] - c.lat) * 110_574) + (($0[0] - c.lon) * 91_000) * (($0[0] - c.lon) * 91_000) }.min()!.squareRoot()
        }
        var pois: [Poi] = [], id = 1
        for n in stride(from: 5, to: g.nodeCount, by: 29) where near(n) < 1500 && pois.count < 24 {
            let c = g.coord(node: n)
            let kind = pois.count % 3
            pois.append(Poi(id: id, name: kind == 0 ? "Starbucks" : kind == 1 ? "Bean \(id)" : "Pump \(id)", lat: c.lat, lon: c.lon,
                            amenity: kind == 2 ? "fuel" : "cafe", brand: kind == 0 ? "Starbucks" : ""))
            id += 1
        }
        pois.append(Poi(id: 99, name: "Far Cafe", lat: o.lat + 0.5, lon: o.lon, amenity: "cafe"))
        XCTAssertGreaterThan(pois.count, 15)
        return (e, try makeIndex(pois), route, req, pois)
    }

    func makeIndex(_ pois: [Poi]) throws -> SearchIndex {
        let path = NSTemporaryDirectory() + UUID().uuidString + ".search.sqlite"
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var sql = """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('region','test'),('osm_timestamp','2026-01-01T00:00:00Z');
            CREATE TABLE place(id INTEGER PRIMARY KEY, kind INT, name TEXT, context TEXT, detail TEXT, lat_e7 INT, lon_e7 INT, rank INT, osm_type TEXT, osm_id INT);
            CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL, brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
            CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            """
        for p in pois {
            sql += "INSERT INTO place VALUES(\(p.id),3,'\(p.name)','Durham 27701','',\(Int(p.lat * 1e7)),\(Int(p.lon * 1e7)),30,'n',\(p.id));"
            sql += "INSERT INTO poi_tag VALUES(\(p.id),'\(p.amenity)','','','\(p.brand)','','');"
        }
        sql += "INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place;"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        return try SearchIndex(path: path)
    }

    func testRankedByDetourAndEqualToReroute() throws {
        let (e, index, route, req, pois) = try setUp()
        let finder = AlongRoute(engine: e, index: index)
        let r = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 5, maxDetourMin: 15, request: req)
        XCTAssertEqual(r.stops.count, 5)
        XCTAssertEqual(r.stops.map(\.detour_min), r.stops.map(\.detour_min).sorted())
        XCTAssertFalse(r.stops.contains { $0.name.hasPrefix("Pump") || $0.name == "Far Cafe" })
        XCTAssertEqual(r.stops[0].categoryLabel, "Coffee")
        for s in r.stops {
            // The detour is the time of the trip through the stop minus the trip itself (rounded to 0.1 min by the API).
            var via = req; via.waypoints = [C(lat: s.lat, lon: s.lon)]
            let full = try XCTUnwrap(e.route(via).route).duration_s - route.duration_s
            XCTAssertEqual(s.detour_min * 60, max(full, 0), accuracy: 6.1, s.name)  // 0.1 min rounding, and a re-route may leave mid-edge at the start
            XCTAssertLessThanOrEqual(s.distance_along_route_m, s.rejoin_along_route_m + route.distance_m)
            XCTAssertLessThanOrEqual(s.distance_from_route_m, 1500)
        }
        XCTAssertGreaterThan(pois.count, r.candidates - 1)
    }

    func testBrandTextMaxDetourAndLimit() throws {
        let (e, index, route, req, _) = try setUp()
        let finder = AlongRoute(engine: e, index: index)
        let sb = try finder.stopsAlongRoute(route: route, query: .text("starbucks"), n: 20, maxDetourMin: 15, request: req)
        XCTAssertFalse(sb.stops.isEmpty)
        XCTAssertTrue(sb.stops.allSatisfy { $0.name == "Starbucks" && $0.brand == "Starbucks" })
        let tight = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 50, maxDetourMin: 0.5, request: req)
        let wide = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 50, maxDetourMin: 15, request: req)
        XCTAssertLessThan(tight.stops.count, wide.stops.count)
        XCTAssertTrue(tight.stops.allSatisfy { $0.detour_min <= 0.5 })
        XCTAssertEqual(try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 2, maxDetourMin: 15, request: req).stops, Array(wide.stops.prefix(2)))
        XCTAssertThrowsError(try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 0))
        XCTAssertTrue(try finder.stopsAlongRoute(route: route, query: .category("bank"), request: req).stops.isEmpty)
    }

    /// The remaining route only: a stop behind the driver is not on the way any more.
    func testRemainingRoute() throws {
        let (e, index, route, req, _) = try setUp()
        let finder = AlongRoute(engine: e, index: index)
        let all = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 50, maxDetourMin: 15, request: req)
        let half = 1500.0  // the places sit along the first ~3 km of the route
        let rest = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 50, maxDetourMin: 15, request: req, alongRangeM: half...route.distance_m)
        XCTAssertFalse(rest.stops.isEmpty)
        // Behind the window start a stop is no longer on the way: it costs at least what it did, and some cost more (or drop out).
        let before = Dictionary(uniqueKeysWithValues: all.stops.map { ($0.id, $0.detour_min) })
        XCTAssertTrue(rest.stops.allSatisfy { $0.detour_min >= (before[$0.id] ?? 0) - 0.1 })
        XCTAssertTrue(rest.stops.contains { $0.detour_min > (before[$0.id] ?? 0) + 0.5 } || rest.stops.count < all.stops.count)
        XCTAssertTrue(rest.stops.allSatisfy { $0.distance_along_route_m <= route.distance_m - half + 1 })
    }

    func testTypedPhrases() {
        XCTAssertEqual(AlongRouteQuery.parse("coffee on my route"), .category("coffee"))
        XCTAssertEqual(AlongRouteQuery.parse("Gas station along the way"), .category("fuel"))
        XCTAssertEqual(AlongRouteQuery.parse("along my route starbucks"), .text("starbucks"))
        XCTAssertEqual(AlongRouteQuery.parse("pharmacy en route"), .category("pharmacy"))
        XCTAssertNil(AlongRouteQuery.parse("coffee"))
        XCTAssertNil(AlongRouteQuery.parse("on my route"))
        XCTAssertNil(AlongRouteQuery.parse("coffee on the wayside"))
        XCTAssertNil(AlongRouteQuery.parse("coffee near me"))
    }
}
