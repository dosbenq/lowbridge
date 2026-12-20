import XCTest
@testable import LowbridgeSearch

final class ResultLinesTests: XCTestCase {
    private func r(_ id: Int, _ name: String, _ ctx: String, kind: Kind = .poi, lat: Double = 35.9, lon: Double = -79.0, d: Double? = nil) -> SearchResult {
        SearchResult(id: id, kind: kind, name: name, context: ctx, location: .init(lat: lat, lon: lon), distanceM: d, score: 0, osm: "n\(id)")
    }

    func testDistinctNamesShowContext() {
        let l = ResultLines.secondaryLines(for: [r(1, "Durham Station", "Durham 27701"), r(2, "Main Street", "Carrboro", kind: .street)])
        XCTAssertEqual(l, ["Durham 27701", "Carrboro"])
    }

    func testEmptyContextFallsBackToKind() {
        XCTAssertEqual(ResultLines.secondaryLines(for: [r(1, "Cafe", "")]), ["Point of interest"])
    }

    func testSameNameDifferentTownsKeepTowns() {
        let l = ResultLines.secondaryLines(for: [r(1, "Chapel Hill Church", "Charlotte 28269"), r(2, "chapel hill church", "Marion 28752")])
        XCTAssertEqual(l, ["Charlotte 28269", "Marion 28752"])
    }

    func testSameNameSameTownUsesDistance() {
        let l = ResultLines.secondaryLines(for: [r(1, "Chapel Hill Church", "Denton", d: 800), r(2, "Chapel Hill Church", "Denton", d: 32000)])
        XCTAssertEqual(l, ["Denton \u{00B7} 0.5 mi", "Denton \u{00B7} 20 mi"])
    }

    func testSameNameSameTownDifferentKind() {
        let l = ResultLines.secondaryLines(for: [r(1, "Chapel Hill", "Durham 27701", kind: .street), r(2, "Chapel Hill", "Durham 27701", kind: .poi)])
        XCTAssertEqual(l, ["Durham 27701 \u{00B7} Street", "Durham 27701 \u{00B7} Point of interest"])
    }

    func testNoFocusFallsBackToCoordinatesThenOsm() {
        let l = ResultLines.secondaryLines(for: [r(1, "A", "X", lat: 35.1, lon: -79.1), r(2, "A", "X", lat: 35.2, lon: -79.2)])
        XCTAssertEqual(l, ["X \u{00B7} 35.100, -79.100", "X \u{00B7} 35.200, -79.200"])
        let same = ResultLines.secondaryLines(for: [r(1, "A", "X"), r(2, "A", "X")])
        XCTAssertEqual(same, ["X \u{00B7} n1", "X \u{00B7} n2"])
    }

    func testListNeverShowsIdenticalRowsForDuplicates() {
        let rows = (0..<5).map { r($0, "Chapel Hill Church", $0 % 2 == 0 ? "" : "Denton", lat: 35.0 + Double($0) * 0.01) }
        let l = ResultLines.secondaryLines(for: rows)
        XCTAssertEqual(Set(l).count, rows.count)
    }
}

/// PL-6: the search-only travel categories resolve, are not in the closed trip-planner list, and match their OSM tags.
final class TravelCategoryTests: XCTestCase {
    func testResolveAndMatch() {
        XCTAssertEqual(StopCategories.resolve("rest stop")?.id, "rest_area")
        XCTAssertEqual(StopCategories.resolve("tourist attraction")?.id, "attraction")
        XCTAssertEqual(StopCategories.category(id: "attraction")?.label, "Attraction")
        XCTAssertFalse(StopCategories.all.contains { $0.id == "attraction" || $0.id == "rest_area" })
        XCTAssertTrue(StopCategories.category(id: "attraction")!.matches(amenity: "", shop: "", cuisine: "", tourism: "museum"))
        XCTAssertTrue(StopCategories.category(id: "rest_area")!.matches(amenity: "", shop: "", cuisine: "", tourism: "picnic_site"))
        XCTAssertFalse(StopCategories.category(id: "attraction")!.matches(amenity: "cafe", shop: "", cuisine: "", tourism: "hotel"))
        XCTAssertEqual(StopCategories.resolve("restroom")?.id, "restroom")
    }
}
