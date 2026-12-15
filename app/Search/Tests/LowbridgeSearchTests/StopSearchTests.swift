import XCTest
import SQLite3
@testable import LowbridgeSearch

/// LB-062: stop categories and brands (docs/interfaces/search.md v1.1).
final class StopSearchTests: XCTestCase {
    static let focus = Coordinate(lat: 35.9940, lon: -78.8986)   // downtown Durham

    struct Poi { var id: Int; var name: String; var lat: Double; var lon: Double
        var amenity = "", shop = "", cuisine = "", brand = "", wikidata = "", tourism = "" }

    /// v1.1 fixture: POIs with poi_tag and brand_fts; row 9 is a street named like a category word.
    func makeIndex(withTags: Bool = true) throws -> SearchIndex {
        let pois = [
            Poi(id: 1, name: "BP", lat: 35.9980, lon: -78.9000, amenity: "fuel", shop: "convenience", brand: "BP", wikidata: "Q152057"),
            Poi(id: 2, name: "Family Fare", lat: 35.9990, lon: -78.9010, amenity: "fuel", brand: "Shell", wikidata: "Q110716465"),
            Poi(id: 3, name: "Gas station", lat: 36.2000, lon: -78.9000, amenity: "fuel"),                  // far, unnamed in OSM
            Poi(id: 4, name: "Daisy Cakes", lat: 35.9950, lon: -78.8990, amenity: "cafe"),
            Poi(id: 5, name: "Press Roast", lat: 35.9945, lon: -78.8980, amenity: "restaurant", cuisine: "american;coffee_shop"),
            Poi(id: 6, name: "Starbucks", lat: 35.9700, lon: -78.9200, amenity: "cafe", cuisine: "coffee_shop", brand: "Starbucks", wikidata: "Q37158"),
            Poi(id: 7, name: "Starbucks", lat: 35.5000, lon: -78.5000, amenity: "cafe", cuisine: "coffee_shop", brand: "Starbucks", wikidata: "Q37158"),
            Poi(id: 8, name: "Walgreens", lat: 35.9900, lon: -78.9100, shop: "chemist", brand: "Walgreens", wikidata: "Q1591889"),
            Poi(id: 10, name: "EV charging station", lat: 35.9960, lon: -78.8970, amenity: "charging_station"),
            Poi(id: 11, name: "Pizza Planet", lat: 35.9930, lon: -78.8950, amenity: "restaurant", cuisine: "pizza"),
            Poi(id: 13, name: "ATM", lat: 35.9955, lon: -78.8990, amenity: "atm"),
            Poi(id: 14, name: "Parking", lat: 35.9942, lon: -78.8988, amenity: "parking"),
            Poi(id: 15, name: "Unscripted Hotel", lat: 35.9970, lon: -78.8990, tourism: "hotel"),
            Poi(id: 16, name: "Road Rest Motel", lat: 36.0100, lon: -78.9000, tourism: "motel"),
            Poi(id: 12, name: "Coffee Cuisine", lat: 35.9935, lon: -78.8960, amenity: "restaurant", cuisine: "italian"),   // name only
        ]
        let path = NSTemporaryDirectory() + UUID().uuidString + ".search.sqlite"
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var sql = """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('region','test'),('osm_timestamp','2026-01-01T00:00:00Z');
            CREATE TABLE place(id INTEGER PRIMARY KEY, kind INT, name TEXT, context TEXT, detail TEXT, lat_e7 INT, lon_e7 INT, rank INT, osm_type TEXT, osm_id INT);
            CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            INSERT INTO place VALUES(9,1,'Coffee House Road','Durham 27701','highway=residential',\(Int(35.9941 * 1e7)),\(Int(-78.8987 * 1e7)),30,'w',900);
            """
        for p in pois {
            sql += "INSERT INTO place VALUES(\(p.id),3,'\(p.name)','Durham 27701','',\(Int(p.lat * 1e7)),\(Int(p.lon * 1e7)),30,'n',\(p.id * 100));"
        }
        sql += "INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place;"
        if withTags {
            sql += """
                CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL, brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
                CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
                """
            for p in pois {
                sql += "INSERT INTO poi_tag VALUES(\(p.id),'\(p.amenity)','\(p.shop)','\(p.cuisine)','\(p.brand)','\(p.wikidata)','\(p.tourism)');"
            }
            sql += "INSERT INTO brand_fts(rowid,brand) VALUES(2,'Shell');"   // builder rule: only brands the name lacks
        }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        return try SearchIndex(path: path)
    }

    func ids(_ idx: SearchIndex, _ text: String, kinds: [Kind]? = nil, category: String? = nil, limit: Int = 10) throws -> [Int] {
        try idx.search(SearchQuery(text: text, focus: Self.focus, kinds: kinds, limit: limit, category: category)).results.map(\.id)
    }

    // MARK: vocabulary

    func testResolveWholePhrases() {
        XCTAssertEqual(StopCategories.resolve("fuel")?.id, "fuel")
        XCTAssertEqual(StopCategories.resolve("Gas Station")?.id, "fuel")
        XCTAssertEqual(StopCategories.resolve("gas")?.id, "fuel")
        XCTAssertEqual(StopCategories.resolve("café")?.id, "coffee")
        XCTAssertEqual(StopCategories.resolve("EV charging")?.id, "ev_charging")
        XCTAssertEqual(StopCategories.resolve("drug store")?.id, "pharmacy")
        XCTAssertEqual(StopCategories.resolve("bathroom")?.id, "restroom")
        XCTAssertEqual(StopCategories.resolve("the nearest coffee shop near me")?.id, "coffee")
        XCTAssertEqual(StopCategories.resolve("stop for coffee")?.id, "coffee")
        XCTAssertEqual(StopCategories.resolve("pharmacy nearby")?.id, "pharmacy")
        XCTAssertEqual(StopCategories.resolve("ATM")?.id, "atm")
        XCTAssertEqual(StopCategories.resolve("find me parking")?.id, "parking")
        XCTAssertEqual(StopCategories.resolve("motel")?.id, "hotel")
    }

    func testResolveDoesNotHijackNamesAndBrands() {
        for t in ["durham station", "duke chapel", "coffee house road", "starbucks", "sheetz", "gas station road", "food lion", "", "  ", "a", "the"] {
            XCTAssertNil(StopCategories.resolve(t), t)
        }
    }

    func testVocabularyIsConsistent() {
        XCTAssertEqual(Set(StopCategories.all.map(\.id)).count, StopCategories.all.count, "duplicate id")
        var seen: [String: String] = [:]
        for c in StopCategories.all {
            XCTAssertFalse(c.amenities.isEmpty && c.shops.isEmpty && c.cuisines.isEmpty && c.tourisms.isEmpty, c.id)
            for p in c.phrases {
                XCTAssertEqual(p, StopCategories.normalise(p).joined(separator: " "), "\(c.id): '\(p)' is not normalised")
                XCTAssertNil(seen[p], "'\(p)' is in both \(seen[p] ?? "") and \(c.id)")
                seen[p] = c.id
                XCTAssertEqual(StopCategories.resolve(p)?.id, c.id, p)
            }
        }
        XCTAssertTrue(StopCategories.category(id: "hotel")!.matches(amenity: "", shop: "", cuisine: "", tourism: "guest_house"))
        XCTAssertTrue(StopCategories.category(id: "coffee")!.matches(amenity: "restaurant", shop: "", cuisine: "american; coffee_shop"))
        XCTAssertFalse(StopCategories.category(id: "coffee")!.matches(amenity: "fuel", shop: "", cuisine: "coffee_shop"))
    }

    // MARK: categories on the fixture

    func testCategoriesNearestFirst() throws {
        let idx = try makeIndex()
        XCTAssertTrue(idx.hasPoiTags)
        XCTAssertEqual(try ids(idx, "fuel"), [1, 2, 3])                 // by distance; the far unnamed-in-OSM station last
        XCTAssertEqual(try ids(idx, "gas station"), [1, 2, 3])
        XCTAssertEqual(try ids(idx, "coffee").prefix(3), [5, 4, 6])     // cuisine rule, amenity=cafe, then the farther Starbucks
        let coffee = try ids(idx, "coffee")                              // a name containing "coffee" is no coffee place:
        XCTAssertEqual(Array(coffee.prefix(4)), [5, 4, 6, 7])           // it only fills the list after all category matches
        XCTAssertEqual(Set(coffee.dropFirst(4)), [9, 12])
        XCTAssertEqual(try ids(idx, "pharmacy"), [8])                   // shop=chemist
        XCTAssertEqual(try ids(idx, "ev charging"), [10])
        XCTAssertEqual(try ids(idx, "pizza"), [11])                     // cuisine-only category
        XCTAssertEqual(try ids(idx, "atm"), [13])                       // I-168
        XCTAssertEqual(try ids(idx, "cash machine"), [13])
        XCTAssertEqual(try ids(idx, "parking lot"), [14])
        XCTAssertEqual(try ids(idx, "hotel"), [15, 16])                 // tourism=hotel, then tourism=motel, nearest first
        XCTAssertEqual(try ids(idx, "place to stay"), [15, 16])
        XCTAssertEqual(try idx.search(SearchQuery(text: "hotel", focus: Self.focus, limit: 1)).results[0].poi?.tourism, "hotel")
        let r = try idx.search(SearchQuery(text: "fuel", focus: Self.focus, limit: 1)).results[0]
        XCTAssertEqual(r.category, "fuel")
        XCTAssertEqual(r.poi, PoiTags(amenity: "fuel", shop: "convenience", cuisine: nil, brand: "BP", brandWikidata: "Q152057"))
        XCTAssertNotNil(r.distanceM)
    }

    func testExplicitCategoryAndFilters() throws {
        let idx = try makeIndex()
        XCTAssertEqual(try ids(idx, "", category: "fuel", limit: 2), [1, 2])      // text ignored, limit applied
        let bbox = try idx.search(SearchQuery(text: "fuel", focus: Self.focus, bbox: [-79.0, 35.9, -78.8, 36.0])).results.map(\.id)
        XCTAssertEqual(bbox, [1, 2])                                              // bbox drops the far station
        XCTAssertEqual(try ids(idx, "coffee", kinds: [.street]), [9])             // poi excluded: plain text search of "coffee", the street
        XCTAssertThrowsError(try ids(idx, "", category: "nope")) { XCTAssertEqual(($0 as? SearchError)?.code, "invalid_query") }
        // no focus: not distance sorted but still all matches, deterministic
        let nf = try idx.search(SearchQuery(text: "fuel")).results
        XCTAssertEqual(Set(nf.map(\.id)), [1, 2, 3]); XCTAssertNil(nf[0].distanceM)
    }

    func testBrands() throws {
        let idx = try makeIndex()
        XCTAssertEqual(try ids(idx, "starbucks"), [6, 7])                          // nearest first
        XCTAssertEqual(try ids(idx, "starb"), [6, 7])                              // prefix while typing
        XCTAssertEqual(try ids(idx, "walgreens"), [8])
        XCTAssertEqual(try ids(idx, "shell"), [2])                                 // brand=Shell, name "Family Fare"
        XCTAssertEqual(try ids(idx, "bp"), [1])
        XCTAssertEqual(try idx.search(SearchQuery(text: "shell", focus: Self.focus)).results[0].poi?.brandWikidata, "Q110716465")
    }

    func testJSONFormHasNewKeys() throws {
        let idx = try makeIndex()
        let q = try JSONDecoder().decode(SearchQuery.self, from: Data(#"{"text":"fuel","focus":{"lat":35.994,"lon":-78.8986},"limit":1}"#.utf8))
        let json = String(data: try JSONEncoder().encode(try idx.search(q)), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"category\":\"fuel\"") && json.contains("\"brand_wikidata\":\"Q152057\""), json)
        let street = String(data: try JSONEncoder().encode(try idx.search(SearchQuery(text: "coffee house road"))), encoding: .utf8)!
        XCTAssertTrue(street.contains("\"poi\":null") && street.contains("\"category\":null"), street)
    }

    // MARK: older indexes

    /// An index without poi_tag (data/m2, data/m6) keeps working: category words are searched as plain text.
    func testOldIndexFallsBackToText() throws {
        let idx = try makeIndex(withTags: false)
        XCTAssertFalse(idx.hasPoiTags)
        XCTAssertEqual(Set(try ids(idx, "coffee")), [9, 12])                       // text matches in names only
        let r = try idx.search(SearchQuery(text: "starbucks", focus: Self.focus)).results
        XCTAssertEqual(r.map(\.id), [6, 7]); XCTAssertNil(r[0].poi); XCTAssertNil(r[0].category)
        XCTAssertEqual(try ids(idx, "fuel", category: nil), [])
    }

    // MARK: real index

    /// Index built by scripts/build_search_index.py into data/i168/ (or LOWBRIDGE_STOP_INDEX). Skipped if absent.
    func realIndexPath() throws -> String {
        let env = ProcessInfo.processInfo.environment["LOWBRIDGE_STOP_INDEX"]
        let path = env ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("data/i168/north-carolina.search.sqlite").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no stop index at \(path)")
        return path
    }

    struct Suite: Decodable {
        struct Q: Decodable { var text: String; var top: Int; var osm: [String]; var expect: String }
        var focus: Coordinate; var queries: [Q]
    }

    func testDurhamStopQueriesOnRealIndex() throws {
        let idx = try SearchIndex(path: try realIndexPath())
        XCTAssertTrue(idx.hasPoiTags)
        let url = Bundle.module.url(forResource: "stop_queries", withExtension: "json")!
        let suite = try JSONDecoder().decode(Suite.self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(suite.queries.count, 10)
        var worst = 0.0
        for q in suite.queries {
            var ms: [Double] = []
            for _ in 0..<5 {
                let r = try idx.search(SearchQuery(text: q.text, focus: suite.focus))
                let head = r.results.prefix(q.top).map(\.osm)
                if q.top == 1 { XCTAssertTrue(q.osm.contains(head.first ?? ""), "\(q.text): got \(head) expected one of \(q.osm)") }
                else { for o in q.osm { XCTAssertTrue(head.contains(o), "\(q.text): \(o) not in top \(q.top): \(head)") } }
                ms.append(r.meta.computeMs)
            }
            worst = max(worst, ms.sorted()[2])
        }
        print("worst stop query median of 5: \(worst) ms")
        XCTAssertLessThan(worst, 100)   // debug build, noisy machine
    }

    /// The 10 original Durham queries must still pass on the rebuilt index.
    func testOriginalDurhamQueriesOnRealIndex() throws {
        let idx = try SearchIndex(path: try realIndexPath())
        struct Old: Decodable { struct Q: Decodable { var text, kind, osm: String }; var focus: Coordinate; var queries: [Q] }
        let url = Bundle.module.url(forResource: "durham_queries", withExtension: "json")!
        let suite = try JSONDecoder().decode(Old.self, from: Data(contentsOf: url))
        for q in suite.queries {
            let r = try idx.search(SearchQuery(text: q.text, focus: suite.focus)).results.first
            XCTAssertEqual(r?.osm, q.osm, q.text); XCTAssertEqual(r?.kind.rawValue, q.kind, q.text)
        }
    }

    /// LB-063: `places(matching:)` returns every match in a box (no nearest-first cut, limit above 50), by category or by words.
    func testPlacesMatchingInBox() throws {
        let idx = try makeIndex()
        let box = [-78.95, 35.95, -78.85, 36.05]   // Durham; leaves out the Starbucks at 35.5 and the fuel at 36.2
        func ids(_ q: SearchQuery) throws -> Set<Int> { Set(try idx.places(matching: q).results.map(\.id)) }
        XCTAssertEqual(try ids(SearchQuery(text: "", bbox: box, kinds: [.poi], category: "coffee")), [4, 5, 6])
        XCTAssertEqual(try ids(SearchQuery(text: "starbucks", bbox: box, kinds: [.poi])), [6])
        XCTAssertEqual(try ids(SearchQuery(text: "starbucks", bbox: [-180, -90, 180, 90], kinds: [.poi])), [6, 7])
        XCTAssertEqual(try idx.places(matching: SearchQuery(text: "", bbox: box, kinds: [.poi], limit: 2000, category: "fuel")).results.count, 2)
        XCTAssertThrowsError(try idx.places(matching: SearchQuery(text: "", kinds: [.poi], category: "fuel")))   // a box is required
        XCTAssertThrowsError(try idx.search(SearchQuery(text: "", bbox: box, limit: 51, category: "fuel")))      // search() keeps its limit of 50
    }
}
