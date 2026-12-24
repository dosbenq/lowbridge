import SQLite3
import XCTest
@testable import LowbridgeSearch

/// The Walk tile's parks: found by what a place is, not by what it is called.
final class ParkTests: XCTestCase {
    let durham = Coordinate(lat: 35.9940, lon: -78.8986)

    /// An index with the builder's columns: (name, detail, degrees north of `durham`, osm type).
    func index(_ rows: [(String, String, Double, String)]) throws -> SearchIndex {
        let path = NSTemporaryDirectory() + "parks-" + UUID().uuidString + ".search.sqlite"
        var db: OpaquePointer?
        sqlite3_open(path, &db)
        var sql = """
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
            INSERT INTO meta VALUES('format','lowbridge-search'),('version','1'),('version_minor','2'),('region','fixture'),('osm_timestamp','');
            CREATE TABLE place(id INTEGER PRIMARY KEY, kind INT, name TEXT, context TEXT, detail TEXT, lat_e7 INT, lon_e7 INT, rank INT, osm_type TEXT, osm_id INT);
            """
        for (i, r) in rows.enumerated() {
            sql += "INSERT INTO place VALUES(\(i + 1), 3, '\(r.0)', 'Durham', '\(r.1)', \(Int(((durham.lat + r.2) * 1e7).rounded())), \(Int((durham.lon * 1e7).rounded())), 25, '\(r.3)', \(i + 1));"
        }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return try SearchIndex(path: path)
    }

    func testFoundByKindNotByName() throws {
        let i = try index([("Duke Gardens", "leisure=garden", 0.010, "w"), ("Park Avenue Deli", "amenity=restaurant", 0.001, "n"),
                           ("Central Park", "leisure=park", 0.004, "w"), ("The Flats", "leisure=nature_reserve", 0.002, "w"),
                           ("Research Business Park", "overture=park", 0.003, "o"), ("Eno Reserve", "overture=nature_reserve", 0.012, "o"), ("Far Park", "leisure=park", 0.050, "w")])
        XCTAssertEqual(try i.parks(near: durham, withinM: 3000).map(\.name), ["The Flats", "Central Park", "Duke Gardens", "Eno Reserve"])
    }

    func testOneParkListedOnceAndTheMappedOneKept() throws {
        let i = try index([("Central Park", "overture=park", 0.001, "o"), ("Central Park", "leisure=park", 0.004, "w"),
                           ("Central Park Gardens", "leisure=garden", 0.0042, "n"), ("Oval Park", "leisure=park", 0.008, "w")])
        let p = try i.parks(near: durham, withinM: 3000)
        XCTAssertEqual(p.map(\.name), ["Central Park", "Oval Park"])
        XCTAssertEqual(p.first?.osm, "w2")
    }

    func testSmallGardensDoNotPushParksOffTheList() throws {
        let i = try index([("North Garden", "leisure=garden", 0.001, "w"), ("South Garden", "leisure=garden", 0.002, "w"),
                           ("Millennium Park", "leisure=park", 0.003, "w"), ("Grant Park", "overture=park", 0.012, "o")])
        XCTAssertEqual(try i.parks(near: durham, withinM: 3000, limit: 3).map(\.name), ["North Garden", "Millennium Park", "Grant Park"])
    }

    func testMappedParksGoBeforeOvertureOnesWhenTheyDoNotAllFit() throws {
        let i = try index([("Millienum Park", "overture=park", 0.001, "o"), ("Peanut Garden", "leisure=garden", 0.002, "w"),
                           ("Millennium Park", "leisure=park", 0.009, "w"), ("Maggie Daley Park", "leisure=park", 0.016, "w")])
        XCTAssertEqual(try i.parks(near: durham, withinM: 3000, limit: 2).map(\.name), ["Millennium Park", "Maggie Daley Park"])
        XCTAssertEqual(try i.parks(near: durham, withinM: 3000, limit: 3).map(\.name), ["Millienum Park", "Millennium Park", "Maggie Daley Park"])
    }

    func testTheNearestAreKeptUpToTheLimit() throws {
        let i = try index((1...20).map { ("Park \($0)", "leisure=park", Double($0) * 0.001, "w") })
        XCTAssertEqual(try i.parks(near: durham, withinM: 3000, limit: 3).map(\.name), ["Park 1", "Park 2", "Park 3"])
    }
}
