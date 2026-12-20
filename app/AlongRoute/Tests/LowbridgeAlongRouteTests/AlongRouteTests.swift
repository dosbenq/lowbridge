import SQLite3
import XCTest
import LowbridgeEngine
import LowbridgeSearch
@testable import LowbridgeAlongRoute

/// LB-063: stops along a route on the committed Durham graph, with a small search index written by the test.
final class AlongRouteTests: XCTestCase {
    static let graph = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../tests/regression/durham.graph").standardized.path
    typealias C = LowbridgeEngine.Coordinate

    struct Poi { var id: Int, name: String, lat: Double, lon: Double, amenity = "", brand = "", tourism = "" }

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
        var req = RouteRequest(origin: C(lat: o.lat, lon: o.lon), destination: C(lat: d.lat, lon: d.lon))
        // The default: detours pay the same turns and delays as the route (LB-094; #198 made intersection costs the default).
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
            sql += "INSERT INTO poi_tag VALUES(\(p.id),'\(p.amenity)','','','\(p.brand)','','\(p.tourism)');"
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
            print("DETOUR-TABLE alongroute \(s.name) detour_s=\(s.detour_min * 60) reroute_s=\(max(full, 0))")
            // Within 10% (LB-094), or 6 s: the 0.1 min rounding, and a re-route may leave mid-edge at the start or turn at the stop.
            XCTAssertEqual(s.detour_min * 60, max(full, 0), accuracy: max(6.1, 0.1 * max(full, 0)), s.name)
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

    /// #179: ranking uses the search cost, the label and `detour_real_min` the clock time. Without avoid options they are the same;
    /// with one the real minutes are never above the cost (the engine test `testRealMinutesExcludeAvoidPenalty` has a case where they differ).
    func testRealMinutesAndLabel() throws {
        let (e, index, route, req, _) = try setUp()
        let finder = AlongRoute(engine: e, index: index)
        let plain = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 50, maxDetourMin: 15, request: req)
        XCTAssertTrue(plain.stops.allSatisfy { $0.detour_real_min == $0.detour_min })
        var avoid = req; avoid.options = RouteOptions(avoid_tolls: true, avoid_highways: true)
        let r = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 50, maxDetourMin: 15, request: avoid)
        XCTAssertFalse(r.stops.isEmpty)
        XCTAssertTrue(r.stops.allSatisfy { $0.detour_real_min <= $0.detour_min + 0.001 })
        var s = AlongRouteStop(id: 1, osm: "n1", name: "Cafe", category: "coffee", categoryLabel: "Coffee", brand: nil, lat: 0, lon: 0,
                               detour_min: 30.2, detour_real_min: 3.4, distance_along_route_m: 0, rejoin_along_route_m: 0, distance_from_route_m: 0, on_route: false)
        XCTAssertEqual(s.detourLabel, "+3 min")   // not "+30 min": the penalty is not time
        s.detour_real_min = 0.2
        XCTAssertEqual(s.detourLabel, "+1 min")
        s.on_route = true
        XCTAssertEqual(s.detourLabel, "on route")
    }

    /// #178: the 100 nearest places by straight-line distance used to be all there was. 130 places hug the first 1.2 km of the route; a
    /// place on a side street at a later turn is farther from the line than all of them, so it was dropped. It is a candidate now,
    /// and a short detour.
    func testJunctionPlaceIsNotDroppedInDenseCategory() throws {
        let (e, _, route, req, _) = try setUp()
        let g = e.graph
        let line = Polyline(route.geometry.coordinates.map { (lat: $0[1], lon: $0[0]) }, routeLength: route.distance_m)
        func distToLine(_ lat: Double, _ lon: Double) -> Double { line.nearest(lat: lat, lon: lon, chunk: 0).dist }
        func pointAt(_ along: Double) -> (lat: Double, lon: Double) {
            let i = (1..<line.cum.count).first { line.cum[$0] >= along } ?? line.cum.count - 1
            let f = (along - line.cum[i - 1]) / max(line.cum[i] - line.cum[i - 1], 1e-9)
            return (line.pts[i - 1].lat + f * (line.pts[i].lat - line.pts[i - 1].lat), line.pts[i - 1].lon + f * (line.pts[i].lon - line.pts[i - 1].lon))
        }
        // A graph node 60 to 500 m beside a turn that is more than 1.5 km along, with a detour under 3 minutes.
        var target: (lat: Double, lon: Double)?
        outer: for m in route.maneuvers where m.type != "depart" && m.type != "arrive" && line.cum[m.geometry_index] > 1500 {
            for k in 0..<g.nodeCount {
                let c = g.coord(node: k)
                let dm = (((c.lat - m.location.lat) * 110_574) * ((c.lat - m.location.lat) * 110_574) + ((c.lon - m.location.lon) * 91_000) * ((c.lon - m.location.lon) * 91_000)).squareRoot()
                guard dm < 500, distToLine(c.lat, c.lon) > 60 else { continue }
                if let d = try e.detours(route: route, points: [Coordinate(lat: c.lat, lon: c.lon)], request: req, maxDetourS: 180)[0], !d.on_route {
                    target = (c.lat, c.lon); break outer
                }
            }
        }
        let t = try XCTUnwrap(target, "no side street at a turn on the test route")
        var pois: [Poi] = []
        for k in 0..<130 {  // 130 cafes within 40 m of the first 1.2 km
            let p = pointAt(Double(k) * 1200 / 130 + 5)
            pois.append(Poi(id: 1000 + k, name: "Dense \(k)", lat: p.lat + (1 + Double(k % 10) * 3) / 110_574, lon: p.lon, amenity: "cafe"))
        }
        pois.append(Poi(id: 7, name: "Junction Cafe", lat: t.lat, lon: t.lon, amenity: "cafe"))
        let finder = AlongRoute(engine: e, index: try makeIndex(pois))
        finder.junctionAwareCandidates = false
        let before = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 50, maxDetourMin: 10, request: req)
        XCTAssertEqual(before.candidates, AlongRoute.maxCandidates)
        XCTAssertFalse(before.candidateIds.contains(7), "the nearest-100 preselection should drop the junction place")
        finder.junctionAwareCandidates = true
        let after = try finder.stopsAlongRoute(route: route, query: .category("coffee"), n: 50, maxDetourMin: 10, request: req)
        XCTAssertTrue(after.candidateIds.contains(7))
        XCTAssertLessThanOrEqual(after.candidates, AlongRoute.maxTotal)
        XCTAssertEqual(Set(after.candidateIds).count, after.candidates)
        let found = try XCTUnwrap(try finder.stopsAlongRoute(route: route, query: .text("junction"), n: 5, maxDetourMin: 10, request: req).stops.first)
        XCTAssertEqual(found.id, 7)
        XCTAssertLessThanOrEqual(found.detour_min, 3)
    }

    /// The selection rules on their own: per-stretch quota and nearest-to-maneuver, no duplicates, never above `maxTotal`.
    func testSelectKeepsEveryStretchAndEveryJunction() {
        var coords: [[Double]] = []
        for i in 0...200 { coords.append([-78.9 + Double(i) * 0.0005, 36.0]) }  // ~9 km east
        let line = Polyline(coords.map { (lat: $0[1], lon: $0[0]) }, routeLength: 9000)
        func place(_ id: Int, _ along: Double, _ dist: Double) -> AlongRoute.Candidate {
            let json = "{\"id\":\(id),\"kind\":\"poi\",\"name\":\"P\(id)\",\"context\":\"\",\"location\":{\"lat\":\(36.0 + dist / 110_574),\"lon\":\(-78.9 + along / 90_000)},\"distance_m\":null,\"score\":0,\"osm\":\"n\(id)\"}"
            return .init(place: try! JSONDecoder().decode(LowbridgeSearch.SearchResult.self, from: Data(json.utf8)), dist: dist, along: along)
        }
        // 150 places within 20 m of the first 2 km, then one place per 400 m farther out at 300 m from the line.
        var pool = (0..<150).map { place($0, Double($0) * 13, Double($0 % 20)) }
        for k in 0..<17 { pool.append(place(500 + k, 2500 + Double(k) * 400, 300)) }
        pool.sort { ($0.dist, $0.place.id) < ($1.dist, $1.place.id) }
        let json = """
            {"type":"turn","modifier":"right","location":{"lat":36.0,"lon":\(-78.9 + 7000 / 90_000)},"geometry_index":155,"bearing_before_deg":90,"bearing_after_deg":180,
             "distance_m":0,"duration_s":0,"street_name":"","ref":"","destination":"","destination_ref":"","exit_ref":"","instruction":"","road":"","distance_before_m":0}
            """
        let man = try! JSONDecoder().decode(Maneuver.self, from: Data(json.utf8))
        let old = Array(pool.prefix(AlongRoute.maxCandidates))
        XCTAssertFalse(old.contains { $0.place.id >= 500 })
        let sel = AlongRoute.select(pool, line: line, maneuvers: [man], corridor: 3000, lo: 0, hi: 9000)
        XCTAssertEqual(Set(sel.map { $0.place.id }).count, sel.count)
        XCTAssertLessThanOrEqual(sel.count, AlongRoute.maxTotal)
        for bucket in 0...2 { XCTAssertTrue(sel.contains { Int($0.along / AlongRoute.chunkM) == bucket }, "stretch \(bucket) has no candidate") }
        XCTAssertGreaterThanOrEqual(sel.filter { $0.place.id >= 500 && $0.along >= 4000 }.count, 2 * AlongRoute.perBucket)  // each far stretch keeps its quota
        XCTAssertTrue(sel.contains { $0.place.id >= 500 && abs($0.along - 7000) < 500 })   // and the ones at the junction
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
        // LB-079: food words are search-only categories; "burgers" is no longer fast food
        XCTAssertEqual(AlongRouteQuery.parse("burgers on my route"), .category("burger"))
        XCTAssertEqual(AlongRouteQuery.parse("thai food along the way"), .category("thai"))
        XCTAssertEqual(AlongRouteQuery.parse("thai on my route")?.label, "Thai")
        XCTAssertEqual(AlongRouteQuery.parse("burgers on my route")?.label, "Burgers")
    }
}
