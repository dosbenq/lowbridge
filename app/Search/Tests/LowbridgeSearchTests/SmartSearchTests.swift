import XCTest
import SQLite3
@testable import LowbridgeSearch

/// Search quality regressions (results/ww/search-quality.md): addresses, states, units, towns, typos.
final class SmartSearchTests: XCTestCase {
    let durham = Coordinate(lat: 35.994, lon: -78.8986)

    private func pack(_ points: [(Int, Double, Double)]) -> (lat0: Int, lon0: Int, hex: String) {
        let p = points.sorted { $0.0 < $1.0 }.map { ($0.0, Int(($0.1 * 1e5).rounded()), Int(($0.2 * 1e5).rounded())) }
        let lat0 = p.map(\.1).min()!, lon0 = p.map(\.2).min()!
        var out: [UInt8] = [], prev = 0
        func put(_ v: Int) { var v = v; while v >= 0x80 { out.append(UInt8(v & 0x7F | 0x80)); v >>= 7 }; out.append(UInt8(v)) }
        for (n, la, lo) in p { put(n - prev); put(la - lat0); put(lo - lon0); prev = n }
        return (lat0, lon0, out.map { String(format: "%02x", $0) }.joined())
    }

    private func makeIndex(addressPoints: Bool = true) throws -> SearchIndex {
        let places: [(Int, Int, String, String, String, Double, Double, Int)] = [  // id, kind, name, context, detail, lat, lon, rank
            (1, 2, "Durham", "", "city", 35.9940, -78.8986, 95),
            (2, 2, "Cary", "", "town", 35.7915, -78.7811, 75),
            (3, 2, "Raleigh", "", "city", 35.7796, -78.6382, 95),
            (4, 2, "Hamlet", "", "town", 34.8846, -79.6948, 70),
            (5, 1, "Cary Street", "Durham 27701", "residential", 35.9930, -78.9000, 30),
            (6, 3, "Sweet Talk Cafe", "27511", "amenity=cafe", 35.7900, -78.7800, 30),
            (7, 3, "Morning Times", "27601", "amenity=cafe", 35.7780, -78.6390, 30),
            (8, 3, "Cocoa Cinnamon", "Durham 27701", "amenity=cafe", 36.0050, -78.9100, 30),
            (9, 0, "115 South Elm Street", "Columbia 27925", "", 35.9170, -76.2510, 10),
            (10, 1, "Vine Street", "Durham 27703", "residential", 35.9800, -78.8500, 30),
            (11, 0, "1130 Vine Street", "Greensboro 27405", "", 36.0900, -79.7500, 10),
            (13, 0, "100 Saint Clair Street", "Durham 27701", "", 36.0100, -78.9000, 10),
            (12, 3, "Unit 2 Brewing", "Durham 27701", "craft=brewery", 35.9960, -78.9010, 15),
        ]
        var sql = """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('version_minor','4'),('region','north-carolina'),('osm_timestamp','');
            CREATE TABLE place(id INTEGER PRIMARY KEY, kind INT, name TEXT, context TEXT, detail TEXT, lat_e7 INT, lon_e7 INT, rank INT, osm_type TEXT, osm_id INT);
            CREATE VIRTUAL TABLE place_fts USING fts5(name, context, content='place', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
            CREATE TABLE poi_tag(id INTEGER PRIMARY KEY, amenity TEXT NOT NULL, shop TEXT NOT NULL, cuisine TEXT NOT NULL, brand TEXT NOT NULL, brand_wikidata TEXT NOT NULL, tourism TEXT NOT NULL);
            INSERT INTO poi_tag VALUES(6,'cafe','','','','',''),(7,'cafe','','','','',''),(8,'cafe','','','','','');
            """
        for p in places {
            sql += "INSERT INTO place VALUES(\(p.0),\(p.1),'\(p.2)','\(p.3)','\(p.4)',\(Int(p.5 * 1e7)),\(Int(p.6 * 1e7)),\(p.7),'n',\(p.0));"
        }
        sql += "INSERT INTO place_fts(rowid,name,context) SELECT id,name,context FROM place;"
        if addressPoints {
            sql += """
                CREATE TABLE addr_street(id INTEGER PRIMARY KEY, name TEXT NOT NULL, context TEXT NOT NULL, locality TEXT NOT NULL,
                  lat_e5 INTEGER NOT NULL, lon_e5 INTEGER NOT NULL, points BLOB NOT NULL);
                CREATE VIRTUAL TABLE addr_fts USING fts5(name, context, locality, content='addr_street', content_rowid='id', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
                """
            let streets: [(Int, String, String, [(Int, Double, Double)])] = [
                (1, "Morehead Avenue", "Durham 27701", [(510, 35.9920, -78.9095), (518, 35.9922, -78.9099), (526, 35.9924, -78.9104)]),
                (2, "Morehead Avenue", "Gastonia 28052", [(518, 35.2600, -81.1900)]),
                (3, "South Columbia Street", "Chapel Hill 27514", [(101, 35.9120, -79.0550), (115, 35.9110, -79.0552)]),
                (4, "Cross Street", "Durham 27701", [(932, 35.9990, -78.8900)]),
                (5, "South Cross Street", "Angier 27501", [(10, 35.5000, -78.7400)]),
                (6, "Saint Clair Street", "Sanford 27330", [(7, 35.4800, -79.1800)]),
            ]
            for s in streets {
                let b = pack(s.3)
                sql += "INSERT INTO addr_street VALUES(\(s.0),'\(s.1)','\(s.2)','',\(b.lat0),\(b.lon0),x'\(b.hex)');"
            }
            sql += "INSERT INTO addr_fts(addr_fts) VALUES('rebuild');"
        }
        let path = NSTemporaryDirectory() + UUID().uuidString + ".search.sqlite"
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        sqlite3_close(db)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return try SearchIndex(path: path)
    }

    private func first(_ idx: SearchIndex, _ text: String, focus: Coordinate? = nil) throws -> SearchResult? {
        try idx.search(SearchQuery(text: text, focus: focus ?? durham, limit: 6)).results.first
    }

    func testHouseNumberFromAddressPoints() throws {
        let idx = try makeIndex()
        XCTAssertTrue(idx.hasAddressPoints)
        for q in ["518 Morehead Avenue", "518 morehead ave", "518 moreh", "518 Morehead Ave Durham", "518 Morehead Ave 27701",
                  "518 Morehead Ave nc", "518 Morehead Ave, Durham, NC 27701", "518 Morehead Ave, Durham, North Carolina",
                  "518 Morehead Ave Ste 200", "518 Morehead Ave #4", "518 Morehead Ave Apt B, Durham, NC", "518 Moerhead Ave", "518 Morehead Ave, Durham, NC 27701, USA"] {
            let r = try first(idx, q)
            XCTAssertEqual(r?.name, "518 Morehead Avenue", q)
            XCTAssertEqual(r?.kind, .address, q)
            XCTAssertEqual(r?.context, "Durham 27701", q)
            XCTAssertEqual(r?.location.lat ?? 0, 35.9922, accuracy: 1e-4, q)
        }
    }

    func testNearestDoorFirstAndZipPicksTheOther() throws {
        let idx = try makeIndex()
        XCTAssertEqual(try first(idx, "518 morehead ave", focus: Coordinate(lat: 35.26, lon: -81.19))?.context, "Gastonia 28052")
        XCTAssertEqual(try first(idx, "518 morehead ave 28052")?.context, "Gastonia 28052")
        XCTAssertEqual(try first(idx, "518 morehead ave gastonia nc")?.context, "Gastonia 28052")
    }

    func testMissingHouseNumberGivesTheStreet() throws {
        let r = try first(try makeIndex(), "520 morehead ave")
        XCTAssertEqual(r?.kind, .street)
        XCTAssertEqual(r?.name, "Morehead Avenue")
        XCTAssertEqual(r?.location.lat ?? 0, 35.9922, accuracy: 1e-4)   // at 518, the closest number on the same side
    }

    func testMissingHouseNumberWithoutAddressPointsGivesTheStreetRow() throws {
        let idx = try makeIndex(addressPoints: false)
        XCTAssertFalse(idx.hasAddressPoints)
        XCTAssertEqual(try first(idx, "4242 vine st")?.name, "Vine Street")
    }

    func testSameNumberElsewhereIsNotTheAddress() throws {
        // "115 S Columbia St" also matches 115 South Elm Street, Columbia through the town's name
        XCTAssertEqual(try first(try makeIndex(), "115 S Columbia St")?.name, "115 South Columbia Street")
    }

    func testDirectionTheListDoesNotHave() throws {
        XCTAssertEqual(try first(try makeIndex(), "932 S Cross St")?.name, "932 Cross Street")
    }

    func testNameWithAWordTheDataDoesNotHave() throws {
        let idx = try makeIndex()
        for q in ["The Sweet Talk Cafe", "Sweet Talk Cafe Downtown", "sweet talk coffeehouse cafe", "Cocoa Cinnamon Lakewood"] {
            XCTAssertEqual(try first(idx, q)?.name, q.lowercased().contains("cocoa") ? "Cocoa Cinnamon" : "Sweet Talk Cafe", q)
        }
        XCTAssertNil(try first(idx, "zzyzx qwerty"))
    }

    func testFloorsAndUnitsAfterAnAddress() {
        func clean(_ s: String) -> String { SearchIndex.cleanText(s, states: ["washington"]) }
        XCTAssertEqual(clean("801 Broadway 5th Floor"), "801 Broadway")
        XCTAssertEqual(clean("1134 E Fletcher Ave A1"), "1134 E Fletcher Ave")
        XCTAssertEqual(clean("801 5th Ave"), "801 5th Ave")
        XCTAssertEqual(clean("Floor and Decor 5th Floor"), "Floor and Decor 5th Floor")
        XCTAssertEqual(clean("500 Pine St, Seattle, WA"), "500 Pine St, Seattle")
        XCTAssertEqual(clean("500 Pine St, Washington"), "500 Pine St, Washington")   // the city as often as the state
    }

    func testSaintIsNotAStreet() throws {
        XCTAssertEqual(SearchIndex.matchExpression("st clair st "), #"("st" OR "street" OR "saint") AND "clair" AND ("st" OR "street")"#)
        // the door is an OSM row; the address list has a street of that name elsewhere, without the number
        for q in ["100 St Clair St", "100 saint clair st", "100 St. Clair Street, Durham"] { XCTAssertEqual(try first(try makeIndex(), q)?.name, "100 Saint Clair Street", q) }
    }

    func testPackedPoints() {
        let b: [UInt8] = [100, 1, 2, 4, 3, 4, 0x80, 0x01, 5, 6]   // 100, 104, 232
        XCTAssertEqual(SearchIndex.point(in: b, number: 104)?.lat, 3)
        XCTAssertEqual(SearchIndex.point(in: b, number: 232)?.lon, 6)
        XCTAssertEqual(SearchIndex.point(in: b, number: 103)?.number, 104)
        XCTAssertNil(SearchIndex.point(in: [], number: 1))
    }

    func testCleanText() {
        func clean(_ s: String) -> String { SearchIndex.cleanText(s, states: ["north-carolina"]) }
        XCTAssertEqual(clean("Cary, NC"), "Cary")
        XCTAssertEqual(clean("Cary, N.C."), "Cary")
        XCTAssertEqual(clean("1 Main St, Cary, NC 27511-1234"), "1 Main St, Cary 27511-1234".replacingOccurrences(of: "-1234", with: ""))
        XCTAssertEqual(clean("5101 Dunlea Ct Ste 105"), "5101 Dunlea Ct")
        XCTAssertEqual(clean("5101 Dunlea Ct #105"), "5101 Dunlea Ct")
        XCTAssertEqual(clean("Unit 2 Brewing"), "Unit 2 Brewing")
        XCTAssertEqual(clean("University of North Carolina"), "University of North Carolina")
        XCTAssertEqual(clean("usa"), "usa")
        XCTAssertEqual(SearchIndex.cleanText("Cary, NC", states: ["test"]), "Cary, NC")
    }

    func testTownNameFirst() throws {
        let idx = try makeIndex()
        for q in ["cary", "Cary, NC", "cary nc", "raleigh, north carolina"] {
            XCTAssertEqual(try first(idx, q)?.kind, .place, q)
        }
        XCTAssertEqual(try first(idx, "cary st")?.name, "Cary Street")
    }

    func testNameWithATownTheContextDoesNotHave() throws {
        let idx = try makeIndex()
        for q in ["sweet talk cafe cary", "Sweet Talk Cafe, Cary, NC", "sweet talk cafe in cary"] {
            XCTAssertEqual(try first(idx, q)?.name, "Sweet Talk Cafe", q)
        }
    }

    func testCategoryInATown() throws {
        let idx = try makeIndex()
        for q in ["coffee in raleigh", "coffee raleigh", "coffee near raleigh, nc"] {
            let r = try first(idx, q)
            XCTAssertEqual(r?.name, "Morning Times", q)
            XCTAssertEqual(r?.category, "coffee", q)
            XCTAssertGreaterThan(r?.distanceM ?? 0, 25_000, q)   // distance stays measured from the user
        }
        XCTAssertEqual(try first(idx, "coffee")?.name, "Cocoa Cinnamon")
    }

    func testTypos() throws {
        let idx = try makeIndex()
        XCTAssertEqual(try first(idx, "hmalet")?.name, "Hamlet")
        XCTAssertEqual(try first(idx, "cocoa cinamon")?.name, "Cocoa Cinnamon")
        XCTAssertEqual(try first(idx, "cpcoa cinnamon")?.name, "Cocoa Cinnamon")
    }

    func testFarDoorDoesNotBeatTheStreetNearby() throws {
        let idx = try makeIndex()
        let r = try idx.search(SearchQuery(text: "1130 vine st", focus: durham, limit: 6)).results
        XCTAssertTrue(r.contains { $0.name == "1130 Vine Street" })
    }

    func testNameThatStartsLikeAUnit() throws {
        XCTAssertEqual(try first(try makeIndex(), "unit 2 brewing")?.name, "Unit 2 Brewing")
    }
}
