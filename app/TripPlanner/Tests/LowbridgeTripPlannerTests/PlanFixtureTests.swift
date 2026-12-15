import Foundation
import XCTest
import LowbridgeEngine
@testable import LowbridgeTripPlanner

/// Expected plans for LB-060 cases (tests/voice/requests.jsonl) on the committed Durham graph and the fixture index (LB-064).
final class PlanFixtureTests: XCTestCase {
    struct Expect: Decodable {
        var status: String
        var origin: String?
        var destination: String?
        var destination_match: String?
        var stops: [String]?          // matched names in visiting order
        var stop_queries: [String]?   // spoken queries in visiting order
        var conflicts: [String]
        var options: [[String]]?      // option codes per conflict
        var deadline: String?
        var fuel: String?
        var avoid: [String]?          // route_request options set to true
        var note_contains: String?
    }
    struct Case: Decodable {
        var id: String
        var adapted: String?
        var from_case: Bool?
        var request: TripRequest?
        var expect: Expect?
    }
    struct File: Decodable { var cases: [Case] }

    static func request(_ c: Case, _ all: [String: [String: Any]]) throws -> TripRequest {
        if let r = c.request { return r }
        let o = try XCTUnwrap(all[c.id])
        if let ctx = o["context"], !(ctx is NSNull) {
            return try Fixture.decode(TripRequest.self, ctx).apply(Fixture.decode(TripEdit.self, o["expected"]!))
        }
        return try Fixture.decode(TripRequest.self, o["expected"]!)
    }

    func testExpectedPlans() throws {
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: Fixture.fixture("plans.json")))
        let all = try Fixture.requestCases()
        let solver = Fixture.solver()
        XCTAssertGreaterThanOrEqual(file.cases.count, 15)
        let dump = ProcessInfo.processInfo.environment["LB064_DUMP"] != nil
        for c in file.cases {
            let req = try Self.request(c, all)
            let plan = try solver.solve(req, context: Fixture.context())
            if dump {
                let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
                print("CASE \(c.id): status=\(plan.status.rawValue) origin=\(plan.origin?.name ?? "-") dest=\(plan.destination?.name ?? "-")/\(plan.destination?.match.rawValue ?? "-") stops=\(plan.stops.map { "\($0.place.query)=\($0.place.name)@\($0.miles_from_origin)" }) depart=\(plan.depart ?? "-") arrive=\(plan.arrive ?? "-") total=\(plan.total.map { "\($0.distance_mi)mi/\($0.minutes)min" } ?? "-") deadline=\(plan.deadline.map { "\($0.status.rawValue)/\($0.spare_min)/b\($0.buffer_min)" } ?? "-") fuel=\(plan.fuel.map { "\($0.status.rawValue)/\($0.miles_to_fuel ?? -1)/\($0.trip_mi)" } ?? "-")")
                for k in plan.conflicts { print("    \(k.code.rawValue): \(k.message) -> \(k.options.map { "\($0.code.rawValue): \($0.message)" })") }
                if !plan.notes.isEmpty { print("    notes: \(plan.notes)") }
            }
            guard let x = c.expect else { if !dump { XCTFail("\(c.id): no expectation") }; continue }
            let id = c.id
            XCTAssertEqual(plan.status.rawValue, x.status, id)
            if let o = x.origin { XCTAssertEqual(plan.origin?.name, o, id) }
            if let d = x.destination { XCTAssertEqual(plan.destination?.name, d, id) }
            if let m = x.destination_match { XCTAssertEqual(plan.destination?.match.rawValue, m, id) }
            if let s = x.stops { XCTAssertEqual(plan.stops.map(\.place.name), s, id) }
            if let q = x.stop_queries { XCTAssertEqual(plan.stops.map(\.place.query), q, id) }
            XCTAssertEqual(plan.conflicts.map(\.code.rawValue), x.conflicts, id)
            if let o = x.options { XCTAssertEqual(plan.conflicts.map { $0.options.map(\.code.rawValue) }, o, id) }
            XCTAssertEqual(plan.deadline?.status.rawValue, x.deadline, id)
            XCTAssertEqual(plan.fuel?.status.rawValue, x.fuel, id)
            if let a = x.avoid {
                let o = plan.route_request?.options
                let set = [("tolls", o?.avoid_tolls), ("highways", o?.avoid_highways), ("ferries", o?.avoid_ferries)].filter { $0.1 == true }.map(\.0)
                XCTAssertEqual(set, a, id)
            }
            if let n = x.note_contains { XCTAssertTrue(plan.notes.contains { $0.contains(n) }, "\(id): \(plan.notes)") }
        }
    }
}
