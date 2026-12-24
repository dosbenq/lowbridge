import Foundation
import XCTest
import LowbridgeEngine
@testable import LowbridgeTripPlanner

/// Properties of the solver on the Durham graph: best order, times add up, determinism, fuel share, deadline buffer.
final class SolverTests: XCTestCase {
    let solver = Fixture.solver()

    /// `order: best` picks the fastest order: compare with routing every order through the engine's own waypoints.
    func testBestOrderIsFastestOfAllOrders() throws {
        let req = TripRequest(destination: TripPlace(query: "Duke Chapel"),
                              stops: [TripStop(kind: .place, query: "Durham Bulls Athletic Park"), TripStop(kind: .place, query: "Costco in Durham"),
                                      TripStop(kind: .place, query: "Carolina Theatre")])
        let plan = try solver.solve(req, context: Fixture.context())
        XCTAssertEqual(plan.status, .ok, "\(plan.conflicts)")
        XCTAssertEqual(plan.stops.count, 3)
        let base = try XCTUnwrap(plan.route_request)
        var best = Double.infinity, bestOrder: [String] = []
        for perm in TripSolver.permutations([0, 1, 2]) {
            var r = base
            r.waypoints = perm.map { i in let s = plan.stops.first { $0.request_index == i }!.place; return EngineCoordinate(lat: s.lat, lon: s.lon) }
            let d = try XCTUnwrap(Fixture.engine.route(r).route).duration_s
            if d < best - 1 { best = d; bestOrder = perm.map { i in plan.stops.first { $0.request_index == i }!.place.name } }
        }
        XCTAssertEqual(plan.stops.map(\.place.name), bestOrder)
        XCTAssertEqual(try XCTUnwrap(plan.total).duration_s, best, accuracy: 1)
        // given order keeps the spoken order
        var given = req; given.order = .given
        XCTAssertEqual(try solver.solve(given, context: Fixture.context()).stops.map(\.request_index), [0, 1, 2])
    }

    func testTimesAddUpAndDeterministic() throws {
        let req = TripRequest(destination: TripPlace(query: "South Point Mall"),
                              stops: [TripStop(kind: .brand, query: "Starbucks", before: "destination"), TripStop(kind: .category, query: "fuel")],
                              arrive_by: "20:00", fuel_range_mi: 40)
        let a = try solver.solve(req, context: Fixture.context()), b = try solver.solve(req, context: Fixture.context())
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        func strip(_ p: Plan) throws -> Data { var p = p; p.timing = PlanTiming(); return try enc.encode(p) }
        XCTAssertEqual(try strip(a), try strip(b))
        let t = try XCTUnwrap(a.total)
        XCTAssertEqual(a.legs.count, a.stops.count + 1)
        XCTAssertEqual(a.legs.map(\.duration_s).reduce(0, +), t.duration_s, accuracy: Double(a.legs.count))
        XCTAssertEqual(t.dwell_s, 300 * Double(a.stops.count))
        let dep = try XCTUnwrap(ISO8601DateFormatter().date(from: a.depart_iso!)), arr = try XCTUnwrap(ISO8601DateFormatter().date(from: a.arrive_iso!))
        XCTAssertEqual(arr.timeIntervalSince(dep), t.duration_s + t.dwell_s, accuracy: 2)
        XCTAssertEqual(a.route_request?.waypoints?.map(\.number), [1, 2])
        XCTAssertEqual(a.route_request?.departure_time, "2026-12-15T07:00:00-05:00")
        // the matched name and the spoken words are both on the plan
        XCTAssertEqual(a.destination?.query, "South Point Mall"); XCTAssertEqual(a.destination?.name, "The Streets at Southpoint")
    }

    /// A charging stop is planned like a gas stop: a public charger, within the safe share of the range, with what is known of its plugs.
    func testChargingStop() throws {
        let req = TripRequest(destination: TripPlace(query: "Duke Chapel"), stops: [TripStop(kind: .category, query: "ev_charging")], fuel_range_mi: 120)
        let p = try solver.solve(req, context: Fixture.context())
        let s = try XCTUnwrap(p.stops.first, "\(p.conflicts)")
        XCTAssertTrue(s.is_fuel)
        XCTAssertNotEqual(s.place.name, "NCSSM")   // tagged private
        XCTAssertEqual(p.fuel?.status, .ok, "\(p.conflicts)")
        XCTAssertTrue(p.notes.contains { $0.hasPrefix(s.place.name + ": ") && $0.contains("CCS") }, "\(p.notes)")
        XCTAssertTrue(p.notes.contains { $0.contains("does not include charging") }, "\(p.notes)")
        // too little range for any charger: it says charger, not gas
        var short = req; short.fuel_range_mi = 1
        let q = try solver.solve(short, context: Fixture.context())
        let c = try XCTUnwrap(q.conflicts.first { $0.code == .fuel_unreachable }, "\(q.conflicts)")
        XCTAssertTrue(c.message.contains("charger") || c.message.contains("EVgo") || c.message.contains("Universal EV"), c.message)
        XCTAssertFalse(c.message.contains("gas station"), c.message)
    }

    /// The fuel stop must be within 80% of the range; a range that only allows the nearer station forces it first.
    func testFuelShareDecidesOrder() throws {
        let req = TripRequest(destination: TripPlace(query: "The Streets at Southpoint"),
                              stops: [TripStop(kind: .brand, query: "Starbucks"), TripStop(kind: .category, query: "fuel")], fuel_range_mi: 40)
        let p = try solver.solve(req, context: Fixture.context())
        let f = try XCTUnwrap(p.fuel)
        XCTAssertEqual(f.safe_share, 0.8); XCTAssertEqual(f.safe_range_mi, 32); XCTAssertEqual(f.status, .ok)
        XCTAssertLessThanOrEqual(try XCTUnwrap(f.miles_to_fuel), 32)
        // with the fuel stop forced last by the spoken order and a range too short for that, the plan says so and offers to reorder
        var tight = req; tight.order = .given; tight.fuel_range_mi = (try XCTUnwrap(p.stops.first { $0.is_fuel }?.miles_from_origin)) + 0.5
        let q = try solver.solve(tight, context: Fixture.context())
        XCTAssertEqual(q.fuel?.status, .unreachable)
        let c = try XCTUnwrap(q.conflicts.first { $0.code == .fuel_unreachable })
        XCTAssertEqual(c.options.first?.code, .fuel_first)
        // applying the option lets the planner put gas first, within the share
        let fixed = try solver.solve(try q.request.apply(try XCTUnwrap(c.options.first?.edit)), context: Fixture.context())
        XCTAssertEqual(fixed.fuel?.status, .ok, "\(fixed.conflicts)")
        XCTAssertTrue(fixed.stops.first?.is_fuel == true)
    }

    /// #186: the station with the smallest detour is not taken when it is beyond the safe share of the range by road and another one is within it.
    func testFuelStopPrefersTheSafeRangeOverTheSmallerDetour() throws {
        // The stations and detours below were worked out with LB-197's street times. With typical speeds (NAV-3) other stations win these cases, and the
        // conflict between the two rules is gone, so this engine keeps the times the case was made with.
        var p = IntersectionParams()
        p.urban_time_factor = ["tertiary": 1.15, "unclassified": 1.15, "residential": 1.25, "living_street": 1.25, "service": 1.25]
        p.rural_time_factor = [:]; p.day_profile = [:]; p.traffic_signals_s = 2; p.urban_junctions_per_km2 = 25; p.minor_road_s_per_km = 0
        let solver = TripSolver(engine: try Engine(graphPath: Fixture.graph, intersectionParams: p), index: Fixture.index())
        func plan(_ dest: String, range: Double) throws -> Plan {
            try solver.solve(TripRequest(destination: TripPlace(query: dest), stops: [TripStop(kind: .category, query: "fuel")], fuel_range_mi: range), context: Fixture.context())
        }
        // The issue's case: to The Streets at Southpoint with 1 mi of range (safe limit 0.8 mi), BP adds 0.4 min but is 0.9 mi away by road;
        // Carolina Food Mart adds 2.8 min and is 0.8 mi away. The planner takes Carolina Food Mart, with no conflict.
        let a = try plan("The Streets at Southpoint", range: 1)
        XCTAssertEqual(a.status, .ok); XCTAssertEqual(a.conflicts.map(\.code), [])
        XCTAssertEqual(a.stops.map(\.place.name), ["Carolina Food Mart"]); XCTAssertEqual(a.fuel?.status, .ok)
        XCTAssertLessThanOrEqual(try XCTUnwrap(a.fuel?.miles_to_fuel), 0.8)
        XCTAssertGreaterThan(try XCTUnwrap(a.stops.first?.detour_min), 2)
        // with a little more range BP is within the safe limit (1.25 mi: 1.0) and has the smaller detour again
        XCTAssertEqual(try plan("The Streets at Southpoint", range: 1.25).stops.map(\.place.name), ["BP"])
        // to Duke Chapel with 1.25 mi of range (safe limit 1.0 mi): Gazelle adds 0.1 min but is 1.1 mi away by road, Family Fare adds 0.9 min
        // and is 0.85 mi away; with 1.5 mi Gazelle is within the limit and wins
        let b = try plan("Duke Chapel", range: 1.25)
        // With turn and intersection costs in the detours (LB-094) Shell, on the same corner as Family Fare (0.85 mi by road), adds 1.7 min
        // against Family Fare's 1.8, so it ranks first: either is right. What matters is that it is not Gazelle (1.1 mi, beyond the limit).
        XCTAssertEqual(b.status, .ok); XCTAssertTrue(["Family Fare", "Shell"].contains(b.stops.first?.place.name ?? ""), "\(b.stops.map(\.place.name))")
        XCTAssertEqual(b.fuel?.status, .ok); XCTAssertLessThanOrEqual(try XCTUnwrap(b.fuel?.miles_to_fuel), 1.0)
        XCTAssertEqual(try plan("Duke Chapel", range: 1.5).stops.map(\.place.name), ["Gazelle"])
    }

    func testDeadlineBufferAndTomorrow() throws {
        // tomorrow with a deadline and no departure: leave as late as the deadline and the buffer allow
        let req = TripRequest(destination: TripPlace(query: "Duke Chapel"), arrive_by: "06:00", day: .tomorrow)
        let p = try solver.solve(req, context: Fixture.context())
        let d = try XCTUnwrap(p.deadline)
        XCTAssertEqual(d.status, .on_time); XCTAssertEqual(d.buffer_min, 5); XCTAssertEqual(d.spare_min, 5)
        XCTAssertTrue(p.depart_iso!.hasPrefix("2026-12-16T05:"), p.depart_iso!)
        XCTAssertTrue(p.notes.contains { $0.hasPrefix("Leave by") })
        // a deadline before the departure
        let past = try solver.solve(TripRequest(destination: TripPlace(query: "Duke Chapel"), arrive_by: "06:30"), context: Fixture.context())
        XCTAssertEqual(past.conflicts.map(\.code), [.deadline_passed])
        // options are TripEdits the app can apply and solve again
        let late = try solver.solve(TripRequest(destination: TripPlace(query: "The Streets at Southpoint"), arrive_by: "08:03", depart_at: "08:00"), context: Fixture.context())
        let opt = try XCTUnwrap(late.conflicts.first?.options.first)
        XCTAssertEqual(opt.code, .leave_earlier)
        let again = try solver.solve(try late.request.apply(try XCTUnwrap(opt.edit)), context: Fixture.context())
        XCTAssertEqual(again.deadline?.status, .on_time, "\(again.deadline.map { "\($0)" } ?? "")")
    }

    func testStopNotFoundAndTooFar() throws {
        let none = try solver.solve(TripRequest(destination: TripPlace(query: "Duke Chapel"), stops: [TripStop(kind: .brand, query: "Wawa")]), context: Fixture.context())
        XCTAssertEqual(none.conflicts.map(\.code), [.stop_not_found]); XCTAssertEqual(none.conflicts[0].options.map(\.code), [.drop_stop])
        XCTAssertEqual(none.conflicts[0].options[0].edit, TripEdit(remove_stops: [0])); XCTAssertTrue(none.stops.isEmpty)
        var cfg = SolverConfig(); cfg.maxDetourMin = 0.01
        let strict = TripSolver(engine: Fixture.engine, index: Fixture.index(), config: cfg)
        let far = try strict.solve(TripRequest(destination: TripPlace(query: "Duke Chapel"), stops: [TripStop(kind: .brand, query: "Starbucks")]), context: Fixture.context())
        XCTAssertEqual(far.conflicts.map(\.code), [.stop_too_far]); XCTAssertEqual(far.stops.map(\.place.name), ["Starbucks"])   // still planned
        XCTAssertEqual(far.status, .conflict)
    }

    func testMissingInputs() throws {
        var ctx = Fixture.context(saved: [:])
        XCTAssertEqual(try solver.solve(TripRequest(destination: TripPlace(query: "home")), context: ctx).conflicts.map(\.code), [.saved_place_missing])
        XCTAssertEqual(try solver.solve(TripRequest(), context: ctx).conflicts.map(\.code), [.no_destination])
        ctx.currentLocation = nil
        XCTAssertEqual(try solver.solve(TripRequest(destination: TripPlace(query: "Duke Chapel")), context: ctx).conflicts.map(\.code), [.no_origin])
    }
}
