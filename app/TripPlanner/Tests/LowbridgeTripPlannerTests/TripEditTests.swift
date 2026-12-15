import Foundation
import XCTest
@testable import LowbridgeTripPlanner

/// TripEdit application (trip_request.md) against the LB-060 edit cases, and the request JSON shape.
final class TripEditTests: XCTestCase {
    func testLB060EditCasesGiveTheirExpectedResult() throws {
        let cases = try Fixture.requestCases().values.filter { !($0["context"] is NSNull) && $0["context"] != nil }
        XCTAssertEqual(cases.count, 10)
        for c in cases {
            let prev = try Fixture.decode(TripRequest.self, c["context"]!)
            let edit = try Fixture.decode(TripEdit.self, c["expected"]!)
            let want = try Fixture.decode(TripRequest.self, c["expected_result"]!)
            XCTAssertEqual(try prev.apply(edit), want.canonical, c["id"] as! String)
        }
    }

    func testRulesAndErrors() throws {
        let prev = TripRequest(destination: TripPlace(query: "X"), stops: [TripStop(kind: .brand, query: "Starbucks"), TripStop(kind: .category, query: "fuel")],
                               arrive_by: "20:00", depart_in_min: 10, avoid: [.tolls])
        // setting arrive_in_min unsets arrive_by; depart_at unsets depart_in_min; avoid add/remove; stops removed then appended
        let r = try prev.apply(TripEdit(remove_stops: [0], add_stops: [TripStop(kind: .brand, query: "Dunkin'")], arrive_in_min: 30, depart_at: "18:00",
                                        add_avoid: [.highways], remove_avoid: [.tolls]))
        XCTAssertNil(r.arrive_by); XCTAssertEqual(r.arrive_in_min, 30); XCTAssertNil(r.depart_in_min); XCTAssertEqual(r.depart_at, "18:00")
        XCTAssertEqual(r.avoid, [.highways]); XCTAssertEqual(r.stops.map(\.query), ["fuel", "Dunkin'"])
        // clear runs first
        XCTAssertNil(try prev.apply(TripEdit(clear: [.arrive_by])).arrive_by)
        XCTAssertThrowsError(try prev.apply(TripEdit(remove_stops: [2])))
        XCTAssertThrowsError(try prev.apply(TripEdit(arrive_by: "19:00", clear: [.arrive_by])))
        // order is "best" with fewer than two stops (score.py canon_request)
        XCTAssertEqual(try prev.apply(TripEdit(remove_stops: [0], order: .given)).order, .best)
    }

    func testJSONRoundTripAndDefaults() throws {
        let r = try JSONDecoder().decode(TripRequest.self, from: Data(#"{"destination": {"query": "Cary"}, "stops": [{"kind": "brand", "query": "Starbucks"}]}"#.utf8))
        XCTAssertEqual(r.destination?.kind, .place); XCTAssertEqual(r.stops[0].where, .on_the_way); XCTAssertEqual(r.order, .best); XCTAssertEqual(r.day, .today)
        let back = try JSONDecoder().decode(TripRequest.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back, r)
        XCTAssertFalse(TripRequest(arrive_by: "25:00").validate().isEmpty)
        XCTAssertFalse(TripRequest(arrive_by: "10:00", arrive_in_min: 5).validate().isEmpty)
    }
}
