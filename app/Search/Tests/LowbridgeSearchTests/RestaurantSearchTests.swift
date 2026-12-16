import XCTest
import SQLite3
@testable import LowbridgeSearch

/// LB-079 (#230): common restaurants, chains, local places and food words around Durham, Raleigh and Chapel Hill, as the app
/// asks for them (SearchQuery(text, focus, limit: 6)). restaurant_queries.json and restaurant_places.json are written by
/// scripts/lb079/make_restaurant_queries.py from the NC index; expected places come from OSM tags, not from search output.
final class RestaurantSearchTests: XCTestCase {
    struct Suite: Decodable {
        struct Q: Decodable { var text: String; var focus: String; var osm: [String]; var expect: String; var category: Bool }
        var foci: [String: Coordinate]; var top: Int; var limit: Int; var queries: [Q]
    }

    static let suite: Suite = {
        let url = Bundle.module.url(forResource: "restaurant_queries", withExtension: "json")!
        return try! JSONDecoder().decode(Suite.self, from: Data(contentsOf: url))
    }()

    /// Builds an index with the builder's schema (search.md v1.2) from restaurant_places.json: ~3k rows of the real index.
    static let fixturePath: String = {
        struct Rows: Decodable { var places: [[Value]] }
        enum Value: Decodable {
            case s(String), d(Double)
            init(from d: Decoder) throws {
                let c = try d.singleValueContainer()
                if let v = try? c.decode(Double.self) { self = .d(v) } else { self = .s(try c.decode(String.self)) }
            }
            var s: String { if case .s(let v) = self { return v }; return "" }
            var d: Double { if case .d(let v) = self { return v }; return 0 }
        }
        let url = Bundle.module.url(forResource: "restaurant_places", withExtension: "json")!
        let rows = try! JSONDecoder().decode(Rows.self, from: Data(contentsOf: url)).places
        let path = NSTemporaryDirectory() + "lb079-" + UUID().uuidString + ".search.sqlite"
        var db: OpaquePointer?
        sqlite3_open(path, &db)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('version_minor','2'),('region','fixture'),('osm_timestamp','');
            CREATE TABLE place(id INTEGER PRIMARY KEY, kind INT, name TEXT, context TEXT, detail TEXT, lat_e7 INT, lon_e7 INT, rank INT, osm_type TEXT, osm_id INT);
            CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL, brand TEXT NOT NULL,
              brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
            CREATE VIRTUAL TABLE brand_fts USING fts5(brand, content='', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            BEGIN;
            """, nil, nil, nil)
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().folding(options: .diacriticInsensitive, locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init))
        }
        func run(_ sql: String, _ vals: [Value]) {
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, sql, -1, &st, nil)
            for (i, v) in vals.enumerated() {
                switch v {
                case .s(let s): sqlite3_bind_text(st, Int32(i + 1), s, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                case .d(let d): sqlite3_bind_double(st, Int32(i + 1), d)
                }
            }
            precondition(sqlite3_step(st) == SQLITE_DONE, String(cString: sqlite3_errmsg(db)))
            sqlite3_finalize(st)
        }
        for r in rows {   // id, kind, name, context, detail, lat, lon, rank, osm, amenity, shop, cuisine, brand, brand_wikidata, tourism
            let osm = r[8].s
            run("INSERT INTO place VALUES(?1,?2,?3,?4,?5,round(?6*1e7),round(?7*1e7),?8,?9,?10)",
                Array(r[0...7]) + [.s(String(osm.prefix(1))), .d(Double(osm.dropFirst())!)])
            if r[9...14].contains(where: { !$0.s.isEmpty }) { run("INSERT INTO poi_tag VALUES(?1,?2,?3,?4,?5,?6,?7)", [r[0]] + Array(r[9...14])) }
            let brand = r[12].s   // builder rule: only brand words the name lacks
            if !brand.isEmpty, !words(brand).isSubset(of: words(r[2].s)) { run("INSERT INTO brand_fts(rowid, brand) VALUES(?1,?2)", [r[0], r[12]]) }
        }
        sqlite3_exec(db, "INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place; COMMIT;", nil, nil, nil)
        return path
    }()

    /// Runs the list; returns the failures ("text @focus: got ...") and the texts with no results.
    static func run(_ idx: SearchIndex) throws -> (failed: [String], empty: [String]) {
        var failed: [String] = [], empty: [String] = []
        for q in suite.queries {
            let rs = try idx.search(SearchQuery(text: q.text, focus: suite.foci[q.focus]!, limit: suite.limit)).results
            if rs.isEmpty { empty.append(q.text) }
            if !rs.prefix(suite.top).contains(where: { q.osm.contains($0.osm) }) {
                failed.append("\(q.text) @\(q.focus): expected \(q.expect), got \(rs.prefix(suite.top).map { "\($0.name) \($0.osm)" })")
            }
        }
        return (failed, empty)
    }

    func check(_ idx: SearchIndex) throws {
        let (failed, empty) = try Self.run(idx)
        let n = Self.suite.queries.count
        print("restaurant queries: \(n - failed.count)/\(n) in the top \(Self.suite.top)\n" + failed.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(n, 30)
        XCTAssertGreaterThanOrEqual(Double(n - failed.count) / Double(n), 0.95, failed.joined(separator: "\n"))
        XCTAssertEqual(empty, [], "no results")
    }

    /// Every phrase of a category (a one-word one also as a plural, a kind of food also as "<phrase> food") resolves to it and
    /// finds something at every focus.
    func checkFoodWordsNeverEmpty(_ idx: SearchIndex, categories: [StopCategory]) throws {
        for (name, focus) in Self.suite.foci.sorted(by: { $0.key < $1.key }) {
            for c in categories {
                for p in c.phrases {
                    var texts = [p]
                    if !p.contains(" "), !p.hasSuffix("s"), p.count > 3 { texts.append(p + "s") }
                    if StopCategories.food.contains(where: { $0.id == c.id }) { texts.append(p + " food") }
                    for t in texts {
                        XCTAssertEqual(StopCategories.resolve(t)?.id, c.id, t)
                        XCTAssertFalse(try idx.search(SearchQuery(text: t, focus: focus, limit: 6)).results.isEmpty, "\(t) @\(name)")
                    }
                }
            }
        }
    }

    func testRestaurantQueriesOnFixture() throws {
        try check(try SearchIndex(path: Self.fixturePath))
    }

    func testFoodWordsNeverEmptyOnFixture() throws {
        let food = StopCategories.food + ["restaurant", "fast_food", "pizza", "coffee"].map { StopCategories.category(id: $0)! }
        try checkFoodWordsNeverEmpty(try SearchIndex(path: Self.fixturePath), categories: food)
    }

    func testResolveFoodWords() {
        for (t, id) in [("thai food", "thai"), ("Thai restaurant", "thai"), ("burgers", "burger"), ("best burgers near me", "burger"),
                        ("restaurants", "restaurant"), ("sandwiches", "sandwich"), ("tacos", "mexican"), ("pizza place", "pizza"),
                        ("chinese food", "chinese"), ("breakfast", "breakfast"), ("pancakes", "breakfast"), ("wings", "chicken"),
                        ("fast food", "fast_food"), ("coffee shop", "coffee"), ("indian food", "indian")] {
            XCTAssertEqual(StopCategories.resolve(t)?.id, id, t)
        }
        XCTAssertEqual(StopCategories.resolve("hot dogs")?.id, "hot_dog")
        for t in ["food lion", "thai lane", "chipotle", "burger king", "restaurant depot", "the pit", "waffle house"] {
            XCTAssertNil(StopCategories.resolve(t), t)
        }
        XCTAssertFalse(StopCategories.all.contains { $0.id == "thai" }, "food categories stay out of the trip planner's closed list")
        XCTAssertEqual(StopCategories.category(id: "thai")?.label, "Thai")
    }

    func testQueryWords() {
        XCTAssertEqual(SearchIndex.tokens("McDonald’s"), ["mcdonalds"])
        XCTAssertEqual(SearchIndex.tokens("Chick-fil-A"), ["chick", "fil", "a"])
        XCTAssertEqual(SearchIndex.tokens("Café Müller's"), ["cafe", "mullers"])
        XCTAssertEqual(SearchIndex.matchExpression("wendys"), "(\"wendys\"* OR \"wendy s\")")
        XCTAssertEqual(SearchIndex.matchExpression("Wendy’s "), "(\"wendys\" OR \"wendy s\")")
        XCTAssertEqual(SearchIndex.matchExpression("mcdonald's"), "(\"mcdonalds\"* OR \"mcdonald s\")")   // no 1-letter prefix term
        XCTAssertEqual(SearchIndex.matchExpression("o'brien"), "(\"obrien\"* OR \"o brien\"*)")
        let q = SearchIndex.queryWords("chipot")
        XCTAssertTrue(SearchIndex.isComplete(name: "Chipotle", q))
        XCTAssertFalse(SearchIndex.isComplete(name: "Chipotle Mexican Grill", q))
        XCTAssertTrue(SearchIndex.isComplete(name: "Cook Out", SearchIndex.queryWords("cookout")))
        XCTAssertTrue(SearchIndex.isComplete(name: "Chick-fil-A", SearchIndex.queryWords("chickf")))
        XCTAssertFalse(SearchIndex.isComplete(name: "Durham Station", SearchIndex.queryWords("durham")))   // one word is no joined prefix
        XCTAssertTrue(SearchIndex.isComplete(name: "McDonald's", SearchIndex.queryWords("mcdonald")))
        XCTAssertEqual(SearchIndex.editDistance("chipolte", "chipotle"), 1)
        XCTAssertEqual(SearchIndex.matchExpression("noodles and company"), "(\"noodles\" OR \"noodle s\") AND \"company\"*")   // names spell it "&"
        XCTAssertTrue(SearchIndex.isComplete(name: "Noodles & Company", SearchIndex.queryWords("noodles and company")))
        XCTAssertTrue(SearchIndex.isComplete(name: "500 West Main Street", SearchIndex.queryWords("500 w main st")))
        XCTAssertFalse(SearchIndex.isComplete(name: "Main St at Chapel Hill St (EB)", SearchIndex.queryWords("main st")))
    }

    // MARK: full NC index (local; skipped when absent)

    /// LOWBRIDGE_SEARCH_INDEX, else data/lb084 (search 1.3, OSM + Overture, LB-084), else data/m8 (search 1.2).
    func realIndex() throws -> SearchIndex {
        let data = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("data")
        let path = ProcessInfo.processInfo.environment["LOWBRIDGE_SEARCH_INDEX"]
            ?? ["lb084", "m8"].map { data.appendingPathComponent("\($0)/north-carolina.search.sqlite").path }
                .first { FileManager.default.fileExists(atPath: $0) } ?? ""
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no NC index at \(path)")
        return try SearchIndex(path: path)
    }

    func testRestaurantQueriesOnRealIndex() throws { try check(try realIndex()) }

    /// LB-084: places only Overture has (overture_queries.json, scripts/lb084/make_overture_queries.py), by name from 2 km away:
    /// >= 90% in the top 5. Needs a search 1.3 index with Overture places.
    func testOvertureQueriesOnRealIndex() throws {
        let idx = try realIndex()
        try XCTSkipUnless(idx.hasSource, "index has no Overture places")
        let url = Bundle.module.url(forResource: "overture_queries", withExtension: "json")!
        let suite = try JSONDecoder().decode(Suite.self, from: Data(contentsOf: url))
        var failed: [String] = []
        for q in suite.queries {
            let rs = try idx.search(SearchQuery(text: q.text, focus: suite.foci[q.focus]!, limit: suite.limit)).results
            if !rs.prefix(suite.top).contains(where: { q.osm.contains($0.osm) }) {
                failed.append("\(q.text): expected \(q.expect), got \(rs.prefix(suite.top).map { "\($0.name) \($0.osm)" })")
            } else {
                XCTAssertEqual(rs.first { q.osm.contains($0.osm) }?.attribution?.hasPrefix("Place data: Overture"), true, q.text)
            }
        }
        let n = suite.queries.count
        print("overture queries: \(n - failed.count)/\(n) in the top \(suite.top)\n" + failed.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(n, 50)
        XCTAssertGreaterThanOrEqual(Double(n - failed.count) / Double(n), 0.9, failed.joined(separator: "\n"))
    }

    func testCategoryWordsNeverEmptyOnRealIndex() throws {
        try checkFoodWordsNeverEmpty(try realIndex(), categories: StopCategories.all + StopCategories.food)
    }
}
