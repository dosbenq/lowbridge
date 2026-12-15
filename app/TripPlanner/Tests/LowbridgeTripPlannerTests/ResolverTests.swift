import Foundation
import XCTest
import LowbridgeSearch
@testable import LowbridgeTripPlanner

/// Fuzzy name resolution on the fixture index: misheard and respelled names find the place the driver meant.
final class ResolverTests: XCTestCase {
    func testMisheardNames() throws {
        let r = PlaceResolver(index: Fixture.index())
        let focus = LowbridgeSearch.Coordinate(lat: Fixture.here.lat, lon: Fixture.here.lon)
        let cases: [(String, String, MatchKind)] = [
            ("South Point Mall", "The Streets at Southpoint", .fuzzy),       // LB-060 vr-024: misheard, and "mall" is a kind word
            ("the Streets at Southpoint", "The Streets at Southpoint", .exact),
            ("Carolina Theater in Durham", "Carolina Theatre", .fuzzy),      // American spelling, town qualifier
            ("Duke Gardens", "Sarah P. Duke Gardens", .fuzzy),
            ("Durham Bulls Park", "Durham Bulls Athletic Park", .fuzzy),
            ("Costco in Durham", "Costco", .fuzzy),
        ]
        for (q, name, match) in cases {
            let p = try XCTUnwrap(try r.resolve(q, focus: focus), q)
            XCTAssertEqual(p.name, name, q); XCTAssertEqual(p.match, match, q); XCTAssertEqual(p.query, q)
        }
        XCTAssertNil(try r.resolve("Zxqv Arena", focus: focus))   // nothing like it: not found, not guessed
    }

    /// #185: abbreviations through the alias table, a number that must match, and a kind prior.
    func testAliasesAndPrior() throws {
        let r = PlaceResolver(index: Fixture.index())
        let focus = LowbridgeSearch.Coordinate(lat: Fixture.here.lat, lon: Fixture.here.lon)
        for q in ["DPAC", "dpac", "the DPAC"] {
            let p = try XCTUnwrap(try r.resolve(q, focus: focus), q)
            XCTAssertEqual(p.name, "Durham Performing Arts Center", q); XCTAssertEqual(p.match, .fuzzy, q); XCTAssertEqual(p.query, q)
        }
        // an alias is the whole utterance: "DPAC parking" is looked up by its words, not turned into the theatre
        XCTAssertNotEqual(try r.resolve("DPAC parking", focus: focus)?.name, "Durham Performing Arts Center")
        // every alias target is a name worth looking for: the table stays short, with no empty entries
        XCTAssertLessThanOrEqual(PlaceAliases.table.count, 12)
        XCTAssertTrue(PlaceAliases.table.values.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(PlaceAliases.targets(for: "RDU")?.first, "Raleigh-Durham International Airport")
        // a number the driver said is part of the name
        XCTAssertGreaterThan(PlaceResolver.similarity(query: "RDU Airport terminal 2", name: "RDU Airport at Terminal 2 (Zone 17)"),
                             PlaceResolver.similarity(query: "RDU Airport terminal 2", name: "RDU Airport at Terminal 1"))
        // not for a street number in front: "123 Main Street" is not marked down against "456 Main Street"
        XCTAssertGreaterThan(PlaceResolver.similarity(query: "123 Main Street", name: "456 Main Street"), 0.7)
    }

    /// Opt-in, on the real NC index: `LOWBRIDGE_NC_INDEX=<data/m8/north-carolina.search.sqlite> swift test --filter testNCAbbreviations` (#185).
    func testNCAbbreviations() throws {
        guard let path = ProcessInfo.processInfo.environment["LOWBRIDGE_NC_INDEX"] else { throw XCTSkip("set LOWBRIDGE_NC_INDEX") }
        let r = PlaceResolver(index: try SearchIndex(path: path))
        let focus = LowbridgeSearch.Coordinate(lat: Fixture.here.lat, lon: Fixture.here.lon)
        for (q, name) in [("DPAC", "Durham Performing Arts Center"), ("RDU", "RDU Airport at Terminal 1"),
                          ("RDU Airport terminal 2", "RDU Airport at Terminal 2 (Zone 17)"), ("Crabtree", "Crabtree Valley Mall")] {
            let p = try XCTUnwrap(try r.resolve(q, focus: focus), q)
            XCTAssertEqual(p.name, name, q)
        }
    }

    /// The kind prior: a mall or theatre over a parking lot or a small neighbourhood with the same name.
    func testKindPrior() throws {
        func r(_ kind: String, rank: Int = 30, _ tags: String = "null") throws -> LowbridgeSearch.SearchResult {
            var x = try JSONDecoder().decode(LowbridgeSearch.SearchResult.self, from: Data(
                #"{"id":1,"kind":"\#(kind)","name":"x","context":"","location":{"lat":0,"lon":0},"distance_m":null,"score":0,"osm":"n1","poi":\#(tags)}"#.utf8))
            x.rank = rank
            return x
        }
        func tag(_ k: String, _ v: String) -> String { #"{"\#(k)":"\#(v)"}"# }
        let (mall, station) = (try r("poi", tag("shop", "mall")), try r("poi", tag("amenity", "bus_station")))
        let (theatre, parking) = (try r("poi", tag("amenity", "theatre")), try r("poi", tag("amenity", "parking")))
        let (city, hood) = (try r("place", rank: 90), try r("place", rank: 35))
        XCTAssertGreaterThan(PlaceResolver.prior(mall), PlaceResolver.prior(station))
        XCTAssertGreaterThan(PlaceResolver.prior(theatre), PlaceResolver.prior(parking))
        XCTAssertGreaterThan(PlaceResolver.prior(city), PlaceResolver.prior(hood))
    }

    func testSimilarity() {
        XCTAssertEqual(PlaceResolver.similarity(query: "Carolina Theater", name: "Carolina Theatre"), 1)
        XCTAssertGreaterThan(PlaceResolver.similarity(query: "Few Kway Varina", name: "Fuquay-Varina"), 0.6)
        XCTAssertGreaterThan(PlaceResolver.similarity(query: "Carter Finlay Stadium", name: "Carter-Finley Stadium"), 0.8)
        XCTAssertLessThan(PlaceResolver.similarity(query: "Starbucks", name: "Duke Chapel"), 0.3)
    }
}
