import XCTest
import SQLite3
@testable import LowbridgeSearch

final class SearchTests: XCTestCase {
    /// Tiny index with the contract schema, built in a temp file.
    func makeIndex(version: String = "1") throws -> SearchIndex {
        let path = NSTemporaryDirectory() + UUID().uuidString + ".search.sqlite"
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let rows = [ // id, kind, name, context, lat, lon, rank
            (1, 0, "101 West Main Street", "Durham 27701", 35.9964, -78.9019, 10),
            (2, 0, "101 West Main Street", "Carrboro 27510", 35.9103, -79.0756, 10),
            (3, 1, "West Main Street", "Durham 27701", 35.9971, -78.9034, 30),
            (4, 2, "Durham", "", 35.9940, -78.8986, 95),
            (5, 3, "Café Müller", "Durham 27701", 35.9950, -78.9000, 25),
        ]
        var sql = """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES('format','lowbridge-search'),('version','\(version)'),('region','test'),('osm_timestamp','2026-01-01T00:00:00Z');
            CREATE TABLE place(id INTEGER PRIMARY KEY, kind INT, name TEXT, context TEXT, detail TEXT, lat_e7 INT, lon_e7 INT, rank INT, osm_type TEXT, osm_id INT);
            CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            """
        for r in rows {
            sql += "INSERT INTO place VALUES(\(r.0),\(r.1),'\(r.2)','\(r.3)','',\(Int(r.4 * 1e7)),\(Int(r.5 * 1e7)),\(r.6),'n',\(r.0 * 100));"
        }
        sql += "INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place;"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        return try SearchIndex(path: path)
    }

    /// v1.3 (LB-084): `place.source` and the `overture_place` side table; a v1.0 file (no column) reports every place as "osm".
    func testSourceAndAttribution() throws {
        XCTAssertFalse(try makeIndex().hasSource)
        XCTAssertEqual(try makeIndex().search(SearchQuery(text: "cafe muller")).results.first?.source, "osm")
        let path = NSTemporaryDirectory() + UUID().uuidString + ".search.sqlite"
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        let sql = """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('version_minor','3'),('region','test'),('osm_timestamp','');
            CREATE TABLE place(id INTEGER PRIMARY KEY, kind INT, name TEXT, context TEXT, detail TEXT, lat_e7 INT, lon_e7 INT, rank INT, osm_type TEXT, osm_id INT);
            ALTER TABLE place ADD COLUMN source TEXT NOT NULL DEFAULT 'osm';
            CREATE TABLE overture_place(id INTEGER PRIMARY KEY, gers_id TEXT NOT NULL, datasets TEXT NOT NULL, licenses TEXT NOT NULL, name TEXT NOT NULL);
            CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            INSERT INTO place(id,kind,name,context,detail,lat_e7,lon_e7,rank,osm_type,osm_id) VALUES(1,3,'Koumi Grill','Durham 27701','amenity=restaurant',359950000,-789000000,30,'n',7);
            INSERT INTO place VALUES(2,3,'Koumi Japanese','Durham 27701','amenity=restaurant',359960000,-789010000,30,'o',8,'overture');
            INSERT INTO place VALUES(3,3,'Koumi Sushi','Durham 27701','amenity=restaurant',359970000,-789020000,30,'o',9,'overture');
            INSERT INTO overture_place VALUES(2,'0000-gers','meta;Foursquare;Overture','CDLA-Permissive-2.0;Apache-2.0','Koumi Japanese');
            INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place;
            """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let idx = try SearchIndex(path: path)
        XCTAssertTrue(idx.hasSource)
        let r = try idx.search(SearchQuery(text: "koumi", focus: Coordinate(lat: 35.995, lon: -78.9))).results
        let by = Dictionary(uniqueKeysWithValues: r.map { ($0.id, $0) })
        XCTAssertEqual(by[1]?.source, "osm"); XCTAssertNil(by[1]?.attribution)
        XCTAssertEqual(by[2]?.source, "overture"); XCTAssertEqual(by[2]?.osm, "o8")
        XCTAssertEqual(by[2]?.attribution, "Place data: Overture Maps Foundation, Foursquare")
        XCTAssertEqual(by[3]?.attribution, "Place data: Overture Maps Foundation")   // no side-table row: no provider credit
        let json = String(data: try JSONEncoder().encode(by[2]!), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"source\":\"overture\""), json)
        let old = #"{"id":5,"kind":"poi","name":"A","context":"","location":{"lat":36,"lon":-79},"distance_m":null,"score":0.5,"osm":"n1"}"#
        XCTAssertEqual(try JSONDecoder().decode(SearchResult.self, from: Data(old.utf8)).source, "osm")   // JSON from before v1.3
        XCTAssertFalse(DataLicenses.texts.contains { $0.text.isEmpty })
        XCTAssertTrue(DataLicenses.cdlaPermissive2.contains("makes available the text of this agreement"))
        XCTAssertTrue(DataLicenses.apache2.contains("END OF TERMS AND CONDITIONS"))
    }

    func testMatchExpression() {
        XCTAssertEqual(SearchIndex.matchExpression("101 w main s"), "\"101\" AND (\"w\" OR \"west\") AND \"main\" AND \"s\"*")
        XCTAssertEqual(SearchIndex.matchExpression("Main St "), "\"main\" AND (\"st\" OR \"street\")")  // trailing space: no prefix
        XCTAssertNil(SearchIndex.matchExpression("  "))
        XCTAssertNil(SearchIndex.matchExpression("d"))  // lone 1-char prefix: too broad
        XCTAssertNil(SearchIndex.matchExpression("-- ''"))
    }

    func testAbbreviationsAndPrefixAndFocus() throws {
        let idx = try makeIndex()
        let focus = Coordinate(lat: 35.9940, lon: -78.8986)
        let r = try idx.search(SearchQuery(text: "101 w main s", focus: focus, limit: 3))
        XCTAssertEqual(r.results.map(\.id), [1, 2])             // Durham first (near), Carrboro second
        XCTAssertEqual(r.results[0].osm, "n100")
        XCTAssertEqual(r.results[0].kind, .address)
        XCTAssertNotNil(r.results[0].distanceM)
        XCTAssertEqual(r.meta.index.region, "test")
        XCTAssertEqual(try idx.search(SearchQuery(text: "main st")).results.map(\.kind).first, .street)  // no focus, street ranks higher
        XCTAssertNil(try idx.search(SearchQuery(text: "main st")).results[0].distanceM)
    }

    func testFiltersAndDiacritics() throws {
        let idx = try makeIndex()
        XCTAssertEqual(try idx.search(SearchQuery(text: "cafe muller")).results.map(\.id), [5])
        XCTAssertEqual(try idx.search(SearchQuery(text: "main", kinds: [.street])).results.map(\.id), [3])
        let carrboro = [-79.2, 35.8, -79.0, 36.0]
        XCTAssertEqual(try idx.search(SearchQuery(text: "101", bbox: carrboro)).results.map(\.id), [2])
        XCTAssertEqual(try idx.search(SearchQuery(text: "   ")).results.count, 0)
        XCTAssertEqual(try idx.search(SearchQuery(text: "zzzz")).results.count, 0)
    }

    func testErrors() throws {
        XCTAssertThrowsError(try SearchIndex(path: "/nonexistent.sqlite")) { XCTAssertEqual(($0 as? SearchError)?.code, "index_missing") }
        XCTAssertThrowsError(try makeIndex(version: "2")) { XCTAssertEqual(($0 as? SearchError)?.code, "index_version") }
        let idx = try makeIndex()
        for q in [SearchQuery(text: "a", limit: 0), SearchQuery(text: "a", limit: 51),
                  SearchQuery(text: "a", bbox: [1, 2, 3]), SearchQuery(text: "a", focus: Coordinate(lat: 99, lon: 0))] {
            XCTAssertThrowsError(try idx.search(q)) { XCTAssertEqual(($0 as? SearchError)?.code, "invalid_query") }
        }
        XCTAssertTrue(SearchError.invalidQuery("x").json.contains("invalid_query"))
    }

    func testJSONForm() throws {
        let q = try JSONDecoder().decode(SearchQuery.self, from: Data(#"{"text":"101 w main s","focus":{"lat":35.994,"lon":-78.8986},"limit":3}"#.utf8))
        let json = String(data: try JSONEncoder().encode(try makeIndex().search(q)), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"compute_ms\"") && json.contains("\"distance_m\"") && json.contains("\"osm_timestamp\""))
    }

    /// CPU time this thread has used.
    private func threadMs() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) * 1000 + Double(t.tv_nsec) / 1e6
    }

    /// Real NC index (data/m2/north-carolina.search.sqlite, built by scripts/build_search_index.py). Skipped if absent.
    func testDurhamQueriesOnRealIndex() throws {
        let env = ProcessInfo.processInfo.environment["LOWBRIDGE_SEARCH_INDEX"]
        let path = env ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("data/m2/north-carolina.search.sqlite").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no NC index at \(path)")
        struct Suite: Codable { struct Q: Codable { var text, kind, osm, expect: String }; var focus: Coordinate; var queries: [Q] }
        let url = Bundle.module.url(forResource: "durham_queries", withExtension: "json")!
        let suite = try JSONDecoder().decode(Suite.self, from: Data(contentsOf: url))
        let idx = try SearchIndex(path: path)
        var worst = 0.0
        for q in suite.queries {
            let query = SearchQuery(text: q.text, focus: suite.focus)
            var ms: [Double] = []
            for _ in 0..<7 {
                let t = threadMs()
                let r = try idx.search(query)
                ms.append(threadMs() - t)
                XCTAssertEqual(r.results.first?.osm, q.osm, q.text)
                XCTAssertEqual(r.results.first?.kind.rawValue, q.kind, q.text)
            }
            print("\(q.text): first call \(ms[0]) ms, best of 7 \(ms.min()!) ms")
            worst = max(worst, ms.min()!)
        }
        // CPU time, so a busy machine's queue for a core is not counted (one index file is searched on the calling thread), and the
        // best run of each query, since a busy machine only ever adds to it. A slower search is slower every time.
        print("worst per-query best of 7: \(worst) ms")
        XCTAssertLessThan(worst, 50)  // debug build
    }

    /// Index rebuilt with the nearest-place fallback (data/m6, #146): "Chapel Hill" rows have a town line. Skipped if absent.
    func testChapelHillHasTownLinesOnM6Index() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("data/m6/north-carolina.search.sqlite").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no m6 index at \(path)")
        let idx = try SearchIndex(path: path)
        let rs = try idx.search(SearchQuery(text: "Chapel Hill", focus: Coordinate(lat: 35.9132, lon: -79.0558), limit: 20)).results
        XCTAssertGreaterThan(rs.count, 5)
        let lines = ResultLines.secondaryLines(for: rs)
        for (r, l) in zip(rs, lines) {
            print("\(r.name) | \(r.kind) | ctx=\(r.context) | line=\(l)")
            if r.kind != .place { XCTAssertFalse(r.context.isEmpty, "\(r.name) has no town") }
        }
        XCTAssertEqual(Set(zip(rs.map(\.name), lines).map { "\($0)|\($1)" }).count, lines.count)  // same-name rows stay distinct
    }
}
