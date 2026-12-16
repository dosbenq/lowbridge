import Foundation
import XCTest
@testable import LowbridgeTripPlanner

final class PlanSummaryTests: XCTestCase {
    private func place(_ name: String, query: String = "") -> ResolvedPlace {
        ResolvedPlace(query: query.isEmpty ? name : query, kind: .place, match: .exact, name: name, context: "", lat: 35.9, lon: -78.9, osm: nil, similarity: 1, category: nil)
    }
    private func plan(stops: [String] = [], arrive: String? = "17:42", spare: Int? = nil, conflict: String? = nil, status: PlanStatus = .ok) -> Plan {
        var p = Plan(status: status, request: TripRequest(destination: TripPlace(query: "x")), origin: nil, destination: place("Riverside Park"),
                     stops: stops.enumerated().map { PlannedStop(request_index: $0.offset, place: place($0.element), where: .on_the_way, detour_min: 3.4, miles_from_origin: 5, is_fuel: false) },
                     legs: [], total: PlanTotal(distance_m: 20000, duration_s: 1500, dwell_s: 0, distance_mi: 12.4, minutes: 25), day: .today,
                     depart: "17:15", depart_iso: nil, arrive: arrive, arrive_iso: nil, deadline: nil, fuel: nil, conflicts: [], notes: [], route_request: nil, timing: PlanTiming())
        if let s = spare { p.deadline = PlanDeadline(arrive_by: "18:00", arrive_by_iso: "", buffer_min: 5, spare_min: s, status: s < 0 ? .late : .on_time) }
        if let c = conflict { p.conflicts = [PlanConflict(code: .deadline_missed, message: c, stop_index: nil, options: [])] }
        return p
    }

    func testClock12() {
        XCTAssertEqual(PlanSummary.clock12("17:05"), "5:05 PM"); XCTAssertEqual(PlanSummary.clock12("00:10"), "12:10 AM")
        XCTAssertEqual(PlanSummary.clock12("12:00"), "12:00 PM"); XCTAssertEqual(PlanSummary.clock12("nope"), "nope")
    }
    func testDuration() {
        XCTAssertEqual(PlanSummary.duration(minutes: 1), "1 minute"); XCTAssertEqual(PlanSummary.duration(minutes: 65), "1 hour 5 minutes")
        XCTAssertEqual(PlanSummary.duration(minutes: 120), "2 hours")
    }
    func testReadBackUsesEngineFactsOnly() {
        XCTAssertEqual(PlanSummary.readBack(plan(stops: ["Shell on Main St", "Dunkin"], spare: 18)),
                       "To Riverside Park with Shell on Main St and Dunkin, 25 minutes, arriving at 5:42 PM, 18 minutes to spare.")
        XCTAssertEqual(PlanSummary.readBack(plan()), "To Riverside Park, 25 minutes, arriving at 5:42 PM.")
    }
    func testReadBackLateAndConflict() {
        let s = PlanSummary.readBack(plan(spare: -7, conflict: "Arrive 17:42, 7 min after 17:35", status: .conflict))
        XCTAssertEqual(s, "To Riverside Park, 25 minutes, arriving at 5:42 PM, 7 minutes late. Arrive 17:42, 7 min after 17:35.")
        XCTAssertEqual(PlanSummary.spareLine(plan(spare: -7)), "7 min late"); XCTAssertEqual(PlanSummary.spareLine(plan(spare: 9)), "9 min to spare")
        XCTAssertNil(PlanSummary.spareLine(plan()))
    }
    func testReadBackWithoutRoute() {
        var p = plan(arrive: nil, conflict: "No route: x", status: .conflict); p.destination = nil
        XCTAssertEqual(PlanSummary.readBack(p), "I could not plan that. No route: x.")
    }
    func testStopLine() {
        let p = plan(stops: ["Shell"])
        XCTAssertEqual(PlanSummary.stopLine(p.stops[0]), "Shell, adds 3 min")
    }
    func testFromSpokenTakesAvoidFromTheApp() throws {
        let json = Data(#"{"destination":{"query":"Riverside Park","kind":"place"},"stops":[{"query":"fuel","kind":"category","where":"on_the_way"}],"arrive_by":"19:30","avoid":["ferries"],"vehicle":{"type":"truck"}}"#.utf8)
        let r = try TripRequest.fromSpoken(json, avoid: [.tolls])
        XCTAssertEqual(r.avoid, [.tolls]); XCTAssertNil(r.vehicle); XCTAssertEqual(r.arrive_by, "19:30"); XCTAssertEqual(r.stops.first?.query, "fuel")
        XCTAssertThrowsError(try TripRequest.fromSpoken(Data(#"{"stops":[]}"#.utf8), avoid: []))
        XCTAssertThrowsError(try TripRequest.fromSpoken(Data(#"{"destination":{"query":"a"},"arrive_by":"7pm"}"#.utf8), avoid: []))
    }
}
