import Foundation
import XCTest
@testable import LowbridgeRegions

final class CoverageTests: XCTestCase {
    /// The manifest the app ships as its default: the real US shape from `scripts/ww/make_us_region.py`.
    private func bundled() throws -> WorldManifest {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Lowbridge/Lowbridge/MapAssets/world.default.json")
        return try WorldManifest.decode(Data(contentsOf: url))
    }

    func testUSPlacesAreInside() throws {
        let c = try bundled().coverage
        for (name, lat, lon) in [("Raleigh", 35.78, -78.64), ("Durham", 35.99, -78.90), ("New York", 40.71, -74.0), ("Seattle", 47.61, -122.33),
                                 ("Miami", 25.76, -80.19), ("Washington DC", 38.90, -77.04), ("Honolulu", 21.31, -157.86),
                                 ("Anchorage", 61.22, -149.9), ("Fairbanks", 64.84, -147.72), ("El Paso", 31.76, -106.49),
                                 ("Attu, west of the antimeridian", 52.9, 172.9), ("Adak", 51.88, -176.65), ("Kodiak", 57.79, -152.41),
                                 ("Detroit", 42.33, -83.05), ("Key West", 24.56, -81.78), ("Bar Harbor", 44.39, -68.2)] {
            XCTAssertTrue(c.contains(lat: lat, lon: lon), name)
        }
    }

    func testOutsideIsOutside() throws {
        let c = try bundled().coverage
        for (name, lat, lon) in [("Paris", 48.85, 2.35), ("London", 51.5, -0.12), ("Toronto", 43.65, -79.38), ("Montreal", 45.5, -73.57),
                                 ("Vancouver", 49.28, -123.12), ("Mexico City", 19.43, -99.13), ("Monterrey", 25.67, -100.31),
                                 ("Havana", 23.11, -82.37), ("Mumbai", 19.07, 72.87), ("Sydney", -33.87, 151.2), ("Null Island", 0, 0),
                                 ("Atlantic Ocean", 35.0, -60.0), ("North Pole", 89.9, 0)] {
            XCTAssertFalse(c.contains(lat: lat, lon: lon), name)
        }
    }

    func testLongitudeWraps() throws {
        let c = try bundled().coverage
        XCTAssertTrue(c.contains(lat: 35.78, lon: -78.64 + 360))
        XCTAssertTrue(c.contains(lat: 52.9, lon: 172.9 - 360))
    }

    func testHolesAndPolygonDecoding() throws {
        let json = """
        {"schema":1,"version":"t","basemaps":[
          {"id":"a","coverage":{"type":"Polygon","coordinates":[[[0,0],[10,0],[10,10],[0,10],[0,0]],[[4,4],[6,4],[6,6],[4,6],[4,4]]]}},
          {"id":"b","file":"v/b.pmtiles","bytes":5,"sha256":"x","coverage":{"type":"MultiPolygon","coordinates":[[[[20,0],[30,0],[30,5],[20,5],[20,0]]]]}}]}
        """
        let m = try WorldManifest.decode(Data(json.utf8)), c = m.coverage
        XCTAssertEqual(m.basemaps.count, 2)
        XCTAssertTrue(c.contains(lat: 2, lon: 2))
        XCTAssertFalse(c.contains(lat: 5, lon: 5), "inside the hole")
        XCTAssertTrue(c.contains(lat: 2, lon: 25), "a second country is just another basemaps entry")
        XCTAssertFalse(c.contains(lat: 2, lon: 15))
    }

    func testManifestFromThePublishScript() throws {
        // The shape publish_basemap.sh writes: relative file, size, hash, zoom range, coverage.
        let json = """
        {"schema":1,"version":"20261215","planet_build":"20261215","basemaps":[{"id":"us","file":"20261215/us-basemap.pmtiles","bytes":8060096638,"sha256":"ab","minzoom":0,"maxzoom":14,"coverage":{"type":"MultiPolygon","coordinates":[[[[-80,30],[-70,30],[-70,40],[-80,40],[-80,30]]]]}}]}
        """
        let m = try WorldManifest.decode(Data(json.utf8))
        XCTAssertEqual(m.basemaps[0].bytes, 8_060_096_638)
        XCTAssertTrue(m.coverage.contains(lat: 35, lon: -75))
    }

    func testManifestWithCellsAndSearch() throws {
        // NAV-8: what refresh_us.py writes. The old manifest (above) has none of these keys and still decodes; unknown keys are ignored.
        let json = """
        {"schema":1,"version":"20261215","planet_build":"20261215","data_version":"us-20270115-v1","released_at":"2027-01-15T00:00:00Z","future_key":{"a":1},
         "cells":{"version":"us-20270115-v1","cells":10350,"osm_date":"261215","files":[]},
         "search":{"version":"us-20261217-v1","index":"search/us-20261217-v1/shards.json","shards":2414,"bytes":2055126532},
         "previous":{"version":"us-20261215-v1"},
         "basemaps":[{"id":"us","coverage":{"type":"MultiPolygon","coordinates":[[[[-80,30],[-70,30],[-70,40],[-80,40],[-80,30]]]]}}]}
        """
        let m = try WorldManifest.decode(Data(json.utf8))
        XCTAssertEqual(m.cells?.version, "us-20270115-v1")
        XCTAssertEqual(m.dataVersion, "us-20270115-v1")
        XCTAssertEqual(m.search?.shards, 2414)
        XCTAssertNil(try WorldManifest.decode(Data(#"{"schema":1,"version":"x","basemaps":[]}"#.utf8)).cells)
    }

    func testLayerAvailability() throws {
        let v2 = try WorldManifest.decode(Data("""
        {"schema":2,"version":"20261215","basemaps":[],"core":{"version":"us-20261215-v1","bytes":9977000000,"cells_version":"us-20261215-v1"},
         "layers":[{"id":"search-us","version":"us-20261217-v1","required":false,"min_app":"1.0","bytes":2055000000,"credits":["Overture Maps"]},
                   {"id":"speeds","version":"1","min_app":"9.0"}]}
        """.utf8))
        let a = LayerAvailability(manifest: v2, appVersion: "1.2")
        XCTAssertEqual(a.state(of: "search-us"), .available(version: "us-20261217-v1"))
        XCTAssertNil(a.message(for: "search-us"))
        XCTAssertEqual(a.state(of: "speeds"), .needsNewerApp(minApp: "9.0"))
        XCTAssertNotNil(a.message(for: "speeds"))
        XCTAssertEqual(a.state(of: "territories"), .missing)
        XCTAssertTrue(a.message(for: "search-us") == nil && a.message(for: "territories")!.contains("Puerto Rico"))
        XCTAssertEqual(a.credits, ["Overture Maps"])
        XCTAssertEqual(v2.core?.cellsVersion, "us-20261215-v1")
        // schema 1: the old `search` entry is the search layer; no manifest yet is "unknown", not "missing"
        let v1 = try WorldManifest.decode(Data(#"{"schema":1,"version":"x","basemaps":[],"search":{"version":"s1","index":"search/s1/shards.json"}}"#.utf8))
        XCTAssertEqual(LayerAvailability(manifest: v1, appVersion: "1.0").state(of: "search-us"), .available(version: "s1"))
        let none = try WorldManifest.decode(Data(#"{"schema":1,"version":"x","basemaps":[]}"#.utf8))
        XCTAssertEqual(LayerAvailability(manifest: none, appVersion: "1.0").state(of: "search-us"), .missing)
        XCTAssertEqual(LayerAvailability(manifest: nil, appVersion: "1.0").state(of: "search-us"), .unknown)
        XCTAssertNil(LayerAvailability(manifest: nil, appVersion: "1.0").message(for: "search-us"))
        XCTAssertEqual(LayerAvailability.compare("1.10", "1.9"), .orderedDescending)
    }

    func testLandmassNotes() {
        XCTAssertEqual(Landmass.of(lat: 21.3, lon: -157.85), .hawaii)
        XCTAssertEqual(Landmass.of(lat: 61.2, lon: -149.9), .alaska)
        XCTAssertEqual(Landmass.of(lat: 35.7, lon: -78.6), .lower48)
        XCTAssertEqual(Landmass.of(lat: 18.4, lon: -66.1), .puertoRico)
        XCTAssertNil(Landmass.of(lat: 51.5, lon: -0.1))
        XCTAssertNotNil(Landmass.noRoadNote(from: (61.2, -149.9), to: (47.6, -122.3)))
        XCTAssertNotNil(Landmass.noRoadNote(from: (21.3, -157.85), to: (35.7, -78.6)))
        XCTAssertNil(Landmass.noRoadNote(from: (35.7, -78.6), to: (36.0, -79.0)))
    }

    func testEmptyCoverageContainsNothing() {
        XCTAssertTrue(Coverage([]).isEmpty)
        XCTAssertFalse(Coverage([]).contains(lat: 35, lon: -78))
    }
}
