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
        XCTAssertNil(try r.resolve("DPAC", focus: focus))   // an abbreviation the index does not know: not found, not guessed
    }

    func testSimilarity() {
        XCTAssertEqual(PlaceResolver.similarity(query: "Carolina Theater", name: "Carolina Theatre"), 1)
        XCTAssertGreaterThan(PlaceResolver.similarity(query: "Few Kway Varina", name: "Fuquay-Varina"), 0.6)
        XCTAssertGreaterThan(PlaceResolver.similarity(query: "Carter Finlay Stadium", name: "Carter-Finley Stadium"), 0.8)
        XCTAssertLessThan(PlaceResolver.similarity(query: "Starbucks", name: "Duke Chapel"), 0.3)
    }
}
