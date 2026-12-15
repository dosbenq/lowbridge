import Foundation
import SQLite3
import XCTest
import LowbridgeEngine
import LowbridgeSearch
@testable import LowbridgeTripPlanner

/// Shared fixtures: the committed Durham graph, a search index built from Fixtures/durham_places.json, a fixed clock.
enum Fixture {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized
    static let graph = root.appending(path: "tests/regression/durham.graph").path
    static let requests = root.appending(path: "tests/voice/requests.jsonl").path
    static let tz = TimeZone(identifier: "America/New_York")!
    /// Tuesday 2026-12-15 07:00 in Durham.
    static let now = ISO8601DateFormatter().date(from: "2026-12-15T07:00:00-05:00")!
    /// Downtown Durham (the LB-062 search focus).
    static let here = EngineCoordinate(lat: 35.9940, lon: -78.8986)
    /// Test "Home": Duke Chapel, a public landmark (OSM way, Durham 27705). Not a real residence.
    static let home = SavedPlace(name: "Home", lat: 36.0016611, lon: -78.9399897)
    static func context(now: Date = now, saved: [String: SavedPlace] = ["home": home]) -> SolveContext {
        SolveContext(now: now, timeZone: tz, currentLocation: here, savedPlaces: saved)
    }

    static let engine: Engine = { let e = try! Engine(graphPath: graph); e.prepare(); return e }()
    static let indexPath: String = try! makeIndex()
    static func index() -> SearchIndex { try! SearchIndex(path: indexPath) }
    static func solver() -> TripSolver { TripSolver(engine: engine, index: index()) }

    static func fixture(_ name: String) -> URL { Bundle.module.url(forResource: "Fixtures/" + name, withExtension: nil)! }

    struct Places: Decodable { var places: [P] }
    struct P: Decodable {
        var id: Int, kind: Int, name: String, lat: Double, lon: Double, rank: Int, osm: String
        var context: String?, detail: String?, amenity: String?, shop: String?, cuisine: String?, brand: String?, brand_wikidata: String?, tourism: String?
    }

    /// A v1.2 search index (search.md) with the fixture places, written to a temporary file once per test run.
    static func makeIndex() throws -> String {
        let places = try JSONDecoder().decode(Places.self, from: Data(contentsOf: fixture("durham_places.json"))).places
        let path = NSTemporaryDirectory() + "lb064-" + UUID().uuidString + ".search.sqlite"
        var db: OpaquePointer?
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw NSError(domain: "sqlite", code: 1) }
        defer { sqlite3_close(db) }
        let schema = """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('version_minor','2'),('region','durham-fixture'),('osm_timestamp','2026-12-14T21:21:00Z'),('built_at','test');
            CREATE TABLE place(id INTEGER PRIMARY KEY, kind INTEGER NOT NULL, name TEXT NOT NULL, context TEXT NOT NULL, detail TEXT NOT NULL,
                               lat_e7 INTEGER NOT NULL, lon_e7 INTEGER NOT NULL, rank INTEGER NOT NULL, osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL);
            CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL, brand TEXT NOT NULL,
                                 brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
            CREATE INDEX poi_tag_amenity ON poi_tag(amenity); CREATE INDEX poi_tag_shop ON poi_tag(shop); CREATE INDEX poi_tag_tourism ON poi_tag(tourism);
            CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw NSError(domain: String(cString: sqlite3_errmsg(db)), code: 2) }
        func exec(_ sql: String, _ vals: [Any]) throws {
            var st: OpaquePointer?
            defer { sqlite3_finalize(st) }
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw NSError(domain: String(cString: sqlite3_errmsg(db)), code: 3) }
            let T = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (i, v) in vals.enumerated() {
                if let s = v as? String { sqlite3_bind_text(st, Int32(i + 1), s, -1, T) } else { sqlite3_bind_int64(st, Int32(i + 1), Int64(v as! Int)) }
            }
            guard sqlite3_step(st) == SQLITE_DONE else { throw NSError(domain: String(cString: sqlite3_errmsg(db)), code: 4) }
        }
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        for p in places {
            try exec("INSERT INTO place VALUES(?,?,?,?,?,?,?,?,?,?)", [p.id, p.kind, p.name, p.context ?? "", p.detail ?? "", Int((p.lat * 1e7).rounded()),
                                                                       Int((p.lon * 1e7).rounded()), p.rank, String(p.osm.prefix(1)), Int(p.osm.dropFirst())!])
            let tags = [p.amenity, p.shop, p.cuisine, p.brand, p.brand_wikidata, p.tourism].map { $0 ?? "" }
            if p.kind == 3 && tags.contains(where: { !$0.isEmpty }) { try exec("INSERT INTO poi_tag VALUES(?,?,?,?,?,?,?)", [p.id] + tags) }
            if let b = p.brand, !b.isEmpty, !p.name.lowercased().contains(b.lowercased()) { try exec("INSERT INTO brand_fts(rowid, brand) VALUES(?,?)", [p.id, b]) }
        }
        sqlite3_exec(db, "INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place; COMMIT", nil, nil, nil)
        return path
    }

    /// The LB-060 cases by id.
    static func requestCases() throws -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        for line in try String(contentsOfFile: requests, encoding: .utf8).split(separator: "\n") {
            let o = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            out[o["id"] as! String] = o
        }
        return out
    }
    static func decode<T: Decodable>(_ t: T.Type, _ o: Any) throws -> T { try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: o)) }
}
