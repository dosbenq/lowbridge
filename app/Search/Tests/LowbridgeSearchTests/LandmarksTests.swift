import XCTest
@testable import LowbridgeSearch

final class LandmarksTests: XCTestCase {
    /// osm, lat, lon, kind, fame, town, name, other names
    static let table = [
        "r1870546\t41.87960\t-87.62370\ttourism=museum\t8\tChicago\tThe Art Institute of Chicago\tArt Institute",
        "w100\t41.86630\t-87.61700\ttourism=museum\t7\tChicago\tField Museum of Natural History\tField Museum",
        "r17379974\t41.94840\t-87.65530\tleisure=stadium\t8\tChicago\tWrigley Field\t",
        "w200\t42.36290\t-71.00640\taeroway=aerodrome\t7\tBoston\tGeneral Edward Lawrence Logan International Airport\tLogan International Airport|BOS Airport",
        "r300\t35.78720\t-78.67050\tamenity=university\t6\tRaleigh\tNorth Carolina State University\tNC State",
        "r400\t42.33940\t-71.09400\ttourism=museum\t6\tBoston\tMuseum of Fine Arts\tMFA",
        "w500\t29.72560\t-95.39050\ttourism=museum\t4\tHouston\tMuseum of Fine Arts\t",
        "r600\t41.79140\t-87.59820\tamenity=university\t2\tChicago\tThe University of Chicago\tUChicago",
        "r700\t41.87190\t-87.64930\tamenity=university\t3\tChicago\tUniversity of Illinois Chicago\tUIC",
    ].joined(separator: "\n")
    let landmarks = Landmarks(tsv: LandmarksTests.table)
    let loop = Coordinate(lat: 41.885, lon: -87.630), boston = Coordinate(lat: 42.3555, lon: -71.0605), durham = Coordinate(lat: 35.994, lon: -78.899)

    private func names(_ text: String, _ focus: Coordinate?) -> [String] {
        landmarks.matches(SearchIndex.queryWords(text), focus: focus).map(\.result.name)
    }

    func testWholeShortAndLongNames() {
        for q in ["Art Institute of Chicago", "art institute", "the art instit", "art institute chicago", "art institute in chicago"] {
            XCTAssertEqual(names(q, loop).first, "The Art Institute of Chicago", q)
        }
        XCTAssertEqual(names("wrigley", loop), ["Wrigley Field"])
        XCTAssertEqual(names("Logan Airport", boston).first, "General Edward Lawrence Logan International Airport")
        XCTAssertEqual(names("NC State University", durham), ["North Carolina State University"])
        XCTAssertEqual(names("Museum of Fine Arts", boston), ["Museum of Fine Arts", "Museum of Fine Arts"])
        XCTAssertEqual(landmarks.matches(SearchIndex.queryWords("Museum of Fine Arts"), focus: boston).first?.result.context, "Boston")
        XCTAssertFalse(landmarks.matches(SearchIndex.queryWords("wrigle"), focus: loop).contains { $0.strong }, "a word half typed is only a start")
        XCTAssertEqual(names("parking", loop), [])
        XCTAssertEqual(names("ar", loop), [])
    }

    func testTheExactNameBeatsANearerPlaceThatOnlyHasTheWords() {
        XCTAssertEqual(names("University of Chicago", loop), ["The University of Chicago", "University of Illinois Chicago"])
    }

    func testCommonWordsDoNotMeanALongerName() {
        let table = [
            "w1\t41.87000\t-87.64700\tamenity=marketplace\t3\tChicago\tMaxwell Street Market\t",
            "n2\t40.08600\t-85.60800\taeroway=aerodrome\t2\tAnderson\tAnderson Regional Airport\tAND Airport",
        ].joined(separator: "\n")
        let l = Landmarks(tsv: table)
        XCTAssertFalse(l.matches(SearchIndex.queryWords("market street"), focus: loop).contains { $0.strong })
        XCTAssertTrue(l.matches(SearchIndex.queryWords("airport"), focus: loop).isEmpty)
        XCTAssertEqual(l.matches(SearchIndex.queryWords("AND Airport"), focus: loop).map(\.result.name), ["Anderson Regional Airport"])
    }

    func testChurchesThatShareANameAreOrderedByDistance() {
        let church = Landmarks(tsv: "r9\t42.48000\t-71.15000\tamenity=place_of_worship\t2\tWoburn\tFirst Baptist Church\t")
        let words = SearchIndex.queryWords("first baptist church")
        let near = row(5, "First Baptist Church", 42.39, -71.03, score: 0.8, osm: "w5")
        XCTAssertEqual(Landmarks.merge(church.matches(words, focus: boston), into: [near], words: words).first?.id, 5)
    }

    func testAPlaceFarAwayStaysBelowOneNearWithTheTypedName() {
        let local = row(3, "Museum of Fine Arts", 35.99, -78.90, score: 0.6, osm: "w3")
        XCTAssertEqual(merged("Museum of Fine Arts", durham, [local]).first?.id, 3)
        // not widely known and far: below what is near with all the words
        let mall = Landmarks(tsv: "w9\t44.29100\t-105.50200\tshop=mall\t1\tGillette\tCity Hall Mall\tCity Hall")
        let words = SearchIndex.queryWords("city hall")
        let out = Landmarks.merge(mall.matches(words, focus: durham), into: [row(4, "Durham City Hall", 35.99, -78.90, score: 0.6, osm: "w4")], words: words)
        XCTAssertEqual(out.map(\.name), ["Durham City Hall", "City Hall Mall"])
    }

    func testAirportListsTheOnesWithFlightsBeforeNearerSmallFields() {
        let l = Landmarks(tsv: [
            "w1\t36.08500\t-78.90000\taeroway=aerodrome\t2\tDurham\tBig Field\t",                       // 10 km, no gates
            "w2\t35.88000\t-78.78800\taeroway=aerodrome\t1\tMorrisville\tRaleigh-Durham Airport\t",       // 16 km, flights
            "w3\t35.99500\t-78.89000\taeroway=aerodrome\t2\tDurham\tSeymour Air Force Base\t",
            "w4\t40.64000\t-73.78000\taeroway=aerodrome\t5\tQueens\tJohn F. Kennedy International Airport\t",
            "w5\t36.00000\t-79.70000\taeroway=aerodrome\t2\tGreensboro\tSmith Reynolds International Airport\t",
        ].joined(separator: "\n"), gates: "w2\t45\nw4\t127")
        XCTAssertEqual(l.airports(near: durham).map(\.name), ["Raleigh-Durham Airport", "Big Field", "Smith Reynolds International Airport"],
                       "a grand name is not flights; the military field and the one 700 km away are left out")
    }

    func testAirportPutsThemFirstAndDropsWhatIsFiledAtThem() {
        let l = Landmarks(tsv: "w2\t35.88000\t-78.78800\taeroway=aerodrome\t2\tMorrisville\tRaleigh-Durham International Airport\t")
        let found = [row(1, "Gate B14", 35.881, -78.789, score: 0.9, osm: "o1", source: "overture"),
                     row(2, "Raleigh-Durham International Airport", 35.882, -78.79, score: 0.8, osm: "w2"),
                     row(3, "Airport Road", 35.93, -79.05, score: 0.7, osm: "w3")]
        XCTAssertEqual(Landmarks.lead(l.airports(near: durham), into: found, filedWithin: 3000).map(\.id), [2, 3], "the data's own copy")
    }

    func testMallPutsTheKnownOnesFirstAndListsEachOnce() {
        let l = Landmarks(tsv: [
            "w1\t35.90400\t-78.94300\tshop=mall\t1\tDurham\tThe Streets at Southpoint\t",
            "w2\t35.83900\t-78.68000\tshop=mall\t2\tRaleigh\tCrabtree Valley Mall\t",
            "w3\t36.90000\t-78.90000\tshop=mall\t2\tFar\tFar Mall\t",
        ].joined(separator: "\n"))
        let found = [row(5, "Loehmann's Plaza", 36.020, -78.940, score: 0.9, osm: "w5"),
                     row(6, "Loehmann's Plaza", 36.021, -78.941, score: 0.8, osm: "w6"),
                     row(7, "The Streets at Southpoint", 35.905, -78.944, score: 0.7, osm: "w7")]
        let out = Landmarks.lead(l.malls(near: durham), into: found)
        XCTAssertEqual(out.map(\.name), ["The Streets at Southpoint", "Crabtree Valley Mall", "Loehmann's Plaza"])
        XCTAssertEqual(out.first?.category, "mall")
    }

    func testThePlainWordsForAirportsAndMalls() {
        for q in ["airport", "Airports", "nearest airport", "airport near me"] { XCTAssertTrue(StopCategories.asksForAirports(q), q) }
        for q in ["airport road", "Boise Airport", "airpor"] { XCTAssertFalse(StopCategories.asksForAirports(q), q) }
        for q in ["mall", "malls", "shopping mall", "nearest shopping center"] { XCTAssertEqual(StopCategories.resolve(q)?.id, "mall", q) }
        XCTAssertNil(StopCategories.resolve("mall of america"))
        XCTAssertTrue(StopCategories.category(id: "mall")!.matches(amenity: "", shop: "mall", cuisine: ""))
    }

    private func row(_ id: Int, _ name: String, _ lat: Double, _ lon: Double, score: Double, osm: String, source: String? = nil) -> SearchResult {
        var r = SearchResult(id: id, kind: .poi, name: name, context: "", location: Coordinate(lat: lat, lon: lon), distanceM: 500, score: score, osm: osm)
        if let source { r.source = source }
        return r
    }

    private func merged(_ text: String, _ focus: Coordinate, _ results: [SearchResult]) -> [SearchResult] {
        let words = SearchIndex.queryWords(text)
        return Landmarks.merge(landmarks.matches(words, focus: focus), into: results, words: words)
    }

    func testThePlaceGoesAboveTheThingsNamedAfterIt() {
        let found = [row(1, "Wrigley Field Parking", 41.947, -87.657, score: 0.99, osm: "n1"),
                     row(2, "Wrigley Field", 41.80, -87.60, score: 0.9, osm: "o2", source: "overture")]   // a listing far from the park
        let out = merged("Wrigley Field", loop, found)
        XCTAssertEqual(out.map(\.name), ["Wrigley Field", "Wrigley Field Parking"])
        XCTAssertEqual(out[0].osm, "r17379974")
        XCTAssertNil(out[0].poi, "a stadium has no amenity, shop or tourism tag")
    }

    func testTheSearchDataCopyOfAPlaceIsKept() {
        var field = row(7, "Field Museum", 41.8662, -87.6169, score: 0.8, osm: "w100")
        field.category = "kept"
        let out = merged("field museum", loop, [field, row(8, "Field Museum", 41.8665, -87.6172, score: 0.7, osm: "o9", source: "overture")])
        XCTAssertEqual(out.map(\.id), [7])
        XCTAssertEqual(out[0].category, "kept")
        XCTAssertGreaterThan(out[0].score, 0.9)
    }

    func testAPlaceOfThatNameNearbyStaysAboveOneFarAway() {
        let local = row(3, "Museum of Fine Arts", 35.99, -78.90, score: 0.83, osm: "w3")
        let out = merged("Museum of Fine Arts", durham, [local])
        XCTAssertEqual(out.first?.id, 3)
        XCTAssertEqual(out.count, 3)
    }

    func testSearchFindsAPlaceWithNoSearchData() async throws {
        let finder = PlaceFinder(archive: nil, gazetteer: nil, landmarks: { [landmarks] in landmarks })
        let art = try await finder.search(SearchQuery(text: "Art Institute of Chicago", focus: loop))
        XCTAssertEqual(art.results.map(\.name), ["The Art Institute of Chicago"])
        XCTAssertEqual(art.results[0].poi?.tourism, "museum")
        let kinds = try await finder.search(SearchQuery(text: "Art Institute of Chicago", focus: loop, kinds: [.address]))
        XCTAssertTrue(kinds.results.isEmpty)
    }

    func testASearchTypedBeforeTheTableIsReadStillGetsThePlace() async throws {
        let gate = DispatchSemaphore(value: 0)
        let finder = PlaceFinder(archive: nil, gazetteer: nil, landmarks: { [landmarks] in
            // only the test opens the gate, after the finder is made: a table read on the caller's thread would time out here
            XCTAssertEqual(gate.wait(timeout: .now() + 5), .success, "the table was read before the finder was made")
            return landmarks
        })
        async let answer = finder.search(SearchQuery(text: "Art Institute of Chicago", focus: loop))
        try await Task.sleep(for: .milliseconds(200))
        gate.signal()
        let found = try await answer
        XCTAssertEqual(found.results.map(\.name), ["The Art Institute of Chicago"])
    }

    func testTheBundledTableHasTheWellKnownPlaces() throws {
        let bundled = try XCTUnwrap(Landmarks.bundled)
        XCTAssertGreaterThan(bundled.places.count, 20_000)
        for (q, lat, lon) in [("Art Institute of Chicago", 41.8796, -87.6237), ("Wrigley Field", 41.9484, -87.6553),
                              ("Metropolitan Museum of Art", 40.7794, -73.9632), ("Fenway Park", 42.3467, -71.0972)] {
            let at = Coordinate(lat: lat, lon: lon)
            let first = bundled.matches(SearchIndex.queryWords(q), focus: at).first?.result
            XCTAssertLessThan(first.map { SearchIndex.haversine($0.location, at) } ?? .infinity, 500, q)
        }
    }
}
