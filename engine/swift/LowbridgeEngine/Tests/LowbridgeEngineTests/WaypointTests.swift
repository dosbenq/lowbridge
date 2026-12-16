import XCTest
@testable import LowbridgeEngine

/// LB-051: stops between origin and destination, routed in order.
final class WaypointTests: XCTestCase {
    func engine() throws -> Engine { let p = tmpPath("waypoints"); try grid().write(p); return try Engine(graphPath: p) }
    // Grid nodes: 0 south-west (35.990, -78.900), 6 north-west, 2 south-east. Direct 0 -> 2 is 20 s; via 6 is 20 + 40 s.
    let a = Coordinate(lat: 35.990, lon: -78.900), stop = Coordinate(lat: 35.992, lon: -78.900, name: "Duke Chapel"), b = Coordinate(lat: 35.990, lon: -78.898)

    func testRoutesThroughStopInOrder() throws {
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [stop]; req.options = RouteOptions(intersection_costs: false)  // exact speed-limit times (#198)
        let r = try XCTUnwrap(try engine().route(req).route)
        XCTAssertEqual(r.duration_s, 60, accuracy: 0.1)
        XCTAssertEqual(r.legs?.map { $0.duration_s }, [20, 40])
        XCTAssertEqual(r.legs?.map { $0.distance_m }.reduce(0, +) ?? 0, r.distance_m, accuracy: 0.2)
        let i = try XCTUnwrap(r.legs?[0].arrive_maneuver_index)
        XCTAssertEqual(r.maneuvers[i].type, "arrive_waypoint")
        XCTAssertEqual(r.maneuvers[i].instruction, "You have arrived at stop 1, Duke Chapel")
        XCTAssertEqual(r.maneuvers.last?.type, "arrive")
        XCTAssertEqual(r.legs?[1].arrive_maneuver_index, r.maneuvers.count - 1)
        // The stop is on the line, at the arrive_waypoint's geometry index; the line is one piece.
        let at = r.geometry.coordinates[r.maneuvers[i].geometry_index]
        XCTAssertEqual(at[1], 35.992, accuracy: 1e-6)
        XCTAssertEqual(r.maneuvers[i + 1].type, "depart")
        XCTAssertEqual(r.maneuvers[i + 1].geometry_index, r.maneuvers[i].geometry_index)
        XCTAssertEqual(r.snapped_origin.lat, 35.990, accuracy: 1e-6)
        XCTAssertEqual(r.snapped_destination.lon, -78.898, accuracy: 1e-6)
        XCTAssertEqual(r.geometry.coordinates.count, r.maneuvers.last!.geometry_index + 1)
    }

    func testNoWaypointsIsUnchanged() throws {
        let e = try engine()
        let plain = e.route(RouteRequest(origin: a, destination: b))
        var empty = RouteRequest(origin: a, destination: b)
        empty.waypoints = []
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        XCTAssertEqual(try enc.encode(e.route(empty).route), try enc.encode(plain.route))
        XCTAssertNil(plain.route?.legs)
        let json = String(decoding: e.route(json: Data(#"{"origin":{"lat":35.99,"lon":-78.9},"destination":{"lat":35.99,"lon":-78.898}}"#.utf8)), as: UTF8.self)
        XCTAssertFalse(json.contains("legs"))
    }

    func testThreeLegsNumberTheStops() throws {
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [stop, Coordinate(lat: 35.992, lon: -78.898)]
        let r = try XCTUnwrap(try engine().route(req).route)
        XCTAssertEqual(r.legs?.count, 3)
        XCTAssertEqual(r.maneuvers.filter { $0.type == "arrive_waypoint" }.map { $0.instruction },
                       ["You have arrived at stop 1, Duke Chapel", "You have arrived at stop 2"])
    }

    /// #121: the stop's number and label are echoed as structured fields, so callers need not parse the English instruction.
    func testStopNumberAndLabelAreEchoed() throws {
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [stop]
        var r = try XCTUnwrap(try engine().route(req).route)
        var m = r.maneuvers[try XCTUnwrap(r.legs?[0].arrive_maneuver_index)]
        XCTAssertEqual([m.waypoint_index, m.waypoint_number], [0, 1])  // no number sent: position + 1
        XCTAssertEqual(m.waypoint_label, "Duke Chapel")
        XCTAssertNil(r.maneuvers.last?.waypoint_number)
        XCTAssertNil(r.legs?[1].waypoint_index)

        // A reroute after stop 1: the remaining stop is sent as number 2.
        req.waypoints = [Coordinate(lat: 35.992, lon: -78.900, name: "Duke Chapel", number: 2)]
        r = try XCTUnwrap(try engine().route(req).route)
        m = r.maneuvers[try XCTUnwrap(r.legs?[0].arrive_maneuver_index)]
        XCTAssertEqual(m.instruction, "You have arrived at stop 2, Duke Chapel")
        XCTAssertEqual([m.waypoint_index, m.waypoint_number], [0, 2])
        XCTAssertEqual([r.legs?[0].waypoint_index, r.legs?[0].waypoint_number], [0, 2])
        XCTAssertEqual(r.legs?[0].waypoint_label, "Duke Chapel")

        // An unnamed stop has no label; two stops keep their own numbers; JSON carries the fields only on stops.
        req.waypoints = [Coordinate(lat: 35.992, lon: -78.900, number: 3), Coordinate(lat: 35.992, lon: -78.898, number: 4)]
        r = try XCTUnwrap(try engine().route(req).route)
        XCTAssertEqual(r.maneuvers.filter { $0.type == "arrive_waypoint" }.map { $0.instruction }, ["You have arrived at stop 3", "You have arrived at stop 4"])
        XCTAssertEqual(r.maneuvers.compactMap { $0.waypoint_number }, [3, 4])
        let json = String(decoding: try engine().route(json: Data(#"{"origin":{"lat":35.99,"lon":-78.9},"destination":{"lat":35.99,"lon":-78.898},"waypoints":[{"lat":35.992,"lon":-78.9,"name":"X","number":5}]}"#.utf8)), as: UTF8.self)
        XCTAssertTrue(json.contains(#""waypoint_number":5"#) && json.contains(#""waypoint_label":"X""#))
        let plain = String(decoding: try engine().route(json: Data(#"{"origin":{"lat":35.99,"lon":-78.9},"destination":{"lat":35.99,"lon":-78.898}}"#.utf8)), as: UTF8.self)
        XCTAssertFalse(plain.contains("waypoint_"))
    }

    func testStopNumberBelowOneIsRejected() throws {
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [Coordinate(lat: 35.992, lon: -78.900, number: 0)]
        XCTAssertEqual(try engine().route(req).error?.code, "invalid_request")
    }

    func testStartHeadingOnlyFirstLegAndOptionsKept() throws {
        var req = RouteRequest(origin: Coordinate(lat: 35.991, lon: -78.8992), destination: Coordinate(lat: 35.99, lon: -78.90))
        req.waypoints = [Coordinate(lat: 35.991, lon: -78.898)]
        req.start_heading_deg = 90
        let r = try XCTUnwrap(try engine().route(req).route)
        XCTAssertGreaterThan(r.geometry.coordinates[1][0], r.geometry.coordinates[0][0])  // leg 1 continues east, as in StartHeadingTests
        XCTAssertEqual(r.legs?.count, 2)
    }

    /// Every leg honours the avoid options: Row 0 (south edge of the grid) is a toll road, so each leg goes round it.
    func testLegsHonourAvoidOptions() throws {
        var f = grid()
        for i in f.edges.indices where f.edges[i].name == "Row 0" { f.edges[i].flags = EdgeFlag.toll }
        let p = tmpPath("waypoints-avoid"); try f.write(p)
        let e = try Engine(graphPath: p)
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [Coordinate(lat: 35.990, lon: -78.899)]  // node 1, on the toll row: 10 s + 10 s on the toll road
        XCTAssertEqual(try XCTUnwrap(e.route(req).route).duration_s, 20, accuracy: 0.1)
        req.options = RouteOptions(avoid_tolls: true)
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertGreaterThan(r.duration_s, 20)  // each leg left the toll row for the next one up
        XCTAssertEqual(r.legs?.count, 2)
    }

    // MARK: leg timing (LB-103)

    /// Row 0 between nodes 1 and 2 is closed Mo-Fr 07:00-09:00 (access:conditional=no). Leg 1 runs node 3 -> node 0 (10 s),
    /// leg 2 node 0 -> node 2: 20 s along Row 0, or 40 s round the closed edge.
    func conditionalEngine() throws -> Engine {
        var f = grid(); f.attrs.append(attrRecord(condFirst: 0, condCount: 1)); f.conds = [condRecord(key: 0, value: 0, weekMask: 0)]; f.weekMasks = [weekdayMask(28, 36)]
        for i in [2, 3] { f.edges[i].attr = 1; f.edges[i].flags = 0x200 }
        let p = tmpPath("waypoints-cond"); try f.write(p); return try Engine(graphPath: p)
    }
    func viaStop(_ e: Engine, at t: String?) throws -> Route {
        var req = RouteRequest(origin: Coordinate(lat: 35.991, lon: -78.900), destination: b)
        req.waypoints = [Coordinate(lat: 35.990, lon: -78.900)]; req.departure_time = t
        req.options = RouteOptions(intersection_costs: false)  // exact speed-limit times (#198)
        return try XCTUnwrap(e.route(req).route)
    }

    func testLaterLegUsesItsOwnDepartureTime() throws {
        let e = try conditionalEngine()
        // Leaves 06:59:55, before the ban; leg 1 takes 10 s, so leg 2 leaves at 07:00:05, inside it, and goes round.
        let r = try viaStop(e, at: "2026-12-15T06:59:55-05:00")
        XCTAssertEqual(r.legs?.map { $0.duration_s }, [10, 40])
        XCTAssertEqual(r.duration_s, 50, accuracy: 0.1)
        XCTAssertTrue(r.warnings.contains { $0.code == "restriction_detour" })
        // Leaves 06:59:30: leg 2 at 06:59:40 is still before the ban. Leaves 07:00:00: leg 1 is already inside it (it does not use Row 0).
        XCTAssertEqual(try viaStop(e, at: "2026-12-15T06:59:30-05:00").legs?.map { $0.duration_s }, [10, 20])
        XCTAssertEqual(try viaStop(e, at: "2026-12-15T06:59:30-05:00").warnings.filter { $0.code == "restriction_detour" }.count, 0)
        XCTAssertEqual(try viaStop(e, at: "2026-12-15T07:00:00-05:00").legs?.map { $0.duration_s }, [10, 40])
        // The same instant in another offset gives the same route; the ban is over by 09:00.
        XCTAssertEqual(try viaStop(e, at: "2026-12-15T11:59:55Z").legs?.map { $0.duration_s }, [10, 40])
        XCTAssertEqual(try viaStop(e, at: "2026-12-15T08:59:55-05:00").legs?.map { $0.duration_s }, [10, 20])
    }

    /// Speed limits on a later leg are read at that leg's departure: 25 mph from 07:00 on edge 2, which is leg 2 (SignsTests fixture).
    func testLaterLegSpeedLimitConditionalUsesItsDepartureTime() throws {
        var f = grid(); f.minor = 2
        for i in 0...3 { f.edges[i].flags = 0x80 | 0x800; f.edges[i].speedKmh = 56 }
        var c = condRecord(key: 7, value: 40, weekMask: 0); c[20] = 1
        f.conds = [c]; f.weekMasks = [weekdayMask(28, 36)]
        f.attrs.append(attrRecord(condFirst: 0, condCount: 1)); f.edges[2].attr = 1; f.edges[2].flags |= 0x200
        let p = tmpPath("waypoints-limits"); try f.write(p); let e = try Engine(graphPath: p)
        func limits(_ t: String) throws -> [String] {
            var req = RouteRequest(origin: a, destination: b); req.waypoints = [Coordinate(lat: 35.990, lon: -78.899)]; req.departure_time = t
            return try XCTUnwrap(e.route(req).route?.speed_limits).map { "\($0.value) \($0.source)" }
        }
        // Leg 1 (node 0 -> 1) takes about 10 s; leaving at 06:59:58, leg 2 (edge 2) starts after 07:00:00. Limits are listed per leg.
        XCTAssertEqual(try limits("2026-12-15T06:59:58-05:00"), ["35 maxspeed", "25 maxspeed:conditional"])
        XCTAssertEqual(try limits("2026-12-15T06:59:00-05:00"), ["35 maxspeed", "35 maxspeed"])
    }

    func testNoDepartureTimeStillOffsetsLaterLegs() throws {
        let e = try conditionalEngine()
        let r = try viaStop(e, at: nil)  // "now" is not a fixed instant, so only check the shape: both legs routed and they add up
        XCTAssertEqual(r.legs?.count, 2)
        XCTAssertEqual(r.legs?.map { $0.duration_s }.reduce(0, +) ?? 0, r.duration_s, accuracy: 0.01)
    }

    // MARK: learned trip constant (LB-104)

    func testLearnedTripConstantOncePerTrip() throws {
        // diamond(): 0 -> 3 and 3 -> 0 over the learned costs (midday band, constant 100 s).
        let p = tmpPath("waypoints-learned"); try diamond().write(p)
        let e = try Engine(graphPath: p, speedsPath: try speedsFile())
        let o = Coordinate(lat: 35.990, lon: -78.900), m = Coordinate(lat: 35.990, lon: -78.898)
        let t = "2026-12-15T12:00:00-05:00"
        func one(_ from: Coordinate, _ to: Coordinate) throws -> Double {
            var r = RouteRequest(origin: from, destination: to); r.departure_time = t; r.options = RouteOptions(cost_model: "learned")
            return try XCTUnwrap(e.route(r).route).duration_s
        }
        let constant = try XCTUnwrap(e.model).costs(departure: ISO8601DateFormatter().date(from: t)).tripConstantS
        XCTAssertEqual(constant, 100)
        let search = [try one(o, m), try one(m, o), try one(o, m)].map { $0 - constant }  // each single trip has the constant once
        var req = RouteRequest(origin: o, destination: m); req.departure_time = t; req.options = RouteOptions(cost_model: "learned")
        req.waypoints = [m, o]
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertEqual(r.legs?.count, 3)
        XCTAssertEqual(r.duration_s, search.reduce(0, +) + constant, accuracy: 0.01)
        XCTAssertEqual(r.legs?.map { $0.duration_s }.reduce(0, +) ?? 0, r.duration_s, accuracy: 0.01)
        XCTAssertEqual(r.legs?[1].duration_s ?? 0, search[1], accuracy: 0.01)
        XCTAssertEqual(r.legs?[0].duration_s ?? 0, search[0] + constant, accuracy: 0.01)
        // Not learned (base costs): no constant anywhere.
        req.options = nil
        let base = try XCTUnwrap(e.route(req).route)
        XCTAssertEqual(base.legs?.map { $0.duration_s }.reduce(0, +) ?? 0, base.duration_s, accuracy: 0.01)
    }

    func testErrors() throws {
        var req = RouteRequest(origin: a, destination: b)
        req.waypoints = [Coordinate(lat: 40, lon: -78.9)]  // far from any road
        let e = try XCTUnwrap(try engine().route(req).error)
        XCTAssertEqual(e.code, "no_road_nearby")
        XCTAssertTrue(e.message.hasPrefix("leg 1:"), e.message)
        req.waypoints = Array(repeating: stop, count: 21)
        XCTAssertEqual(try engine().route(req).error?.code, "invalid_request")
        req.waypoints = [Coordinate(lat: 95, lon: 0)]
        XCTAssertEqual(try engine().route(req).error?.code, "invalid_request")
    }
}
