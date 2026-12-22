import Foundation
import XCTest
@testable import LowbridgeEngine
@testable import LowbridgeHorizon

/// The "what's ahead" feed (LB-047) on the HorizonProfileTests fixture, and its speed limit against route.speed_limits on Durham.
final class AheadTests: XCTestCase {
    typealias P = HorizonProfileTests
    let cfg = HorizonConfig(ahead_m: 440, trailing_m: 100, sub_path_m: 300, min_probability: 0.01, max_depth: 1)

    /// Drives `fixes` through a provider and a feed; returns the feed's state after each.
    func drive(_ route: [String]?, _ fixes: [(String, Double)]) throws -> [AheadState] {
        let (f, e) = P.fixture()
        let h = try HorizonProfileTests.helper().horizon(f, cfg)
        var feed = AheadFeed(), out: [AheadState] = []
        if let r = route { try feed.apply(h.setRoute(HorizonRoute(edges: r.map { e[$0]! }))) }
        for (k, (edge, off)) in fixes.enumerated() {
            out.append(try feed.apply(h.update(fix: HorizonProfileTests.helper().fix(e[edge]!, off, Double(k * 5)))))
            XCTAssertEqual(feed.store.snapshot, h.store.snapshot)
        }
        return out
    }

    /// NAV-6: an unsigned stretch of the same road keeps the last posted limit (flagged inferred); another road, or too far on, does not.
    func testLimitCarriedOverAnUnsignedStretchOfTheSameRoad() {
        func road(_ at: Double, _ name: String) -> RoadSpot {
            RoadSpot(at_m: at, road_class: "primary", name: name, ref: "", road: name, link: false, roundabout: false, tunnel: false, bridge: false, toll: false)
        }
        let posted = SpeedSpot(at_m: 0, value: 45, unit: "mph", limit_mps: 20.1, source: "maxspeed"), none = SpeedSpot(at_m: 800)
        let roads = [road(0, "US-89")], other = [road(0, "US-89"), road(700, "Main Street")]
        XCTAssertEqual(AheadFeed.carried(from: none, at: 1200, speeds: [posted, none], roads: roads)?.value, 45)
        XCTAssertNil(AheadFeed.carried(from: none, at: 1200, speeds: [posted, none], roads: other))        // the road changed in between
        XCTAssertNil(AheadFeed.carried(from: none, at: 6000, speeds: [posted, none], roads: roads))        // more than 5 km since the sign
        XCTAssertNil(AheadFeed.carried(from: none, at: 100, speeds: [none], roads: roads))                  // nothing was ever posted
    }

    func testFreeDriveLimitFeaturesRestrictionAndNoTurn() throws {
        let s = try drive(nil, [("0-1", 10)])[0]
        XCTAssertEqual(s.mode, "free")
        XCTAssertEqual(s.speedLimit?.value, 35); XCTAssertEqual(s.speedLimit?.unit, "mph"); XCTAssertEqual(s.speedLimit?.conditional, false)
        XCTAssertEqual(s.speedLimit?.next?.value, 25); XCTAssertEqual(s.speedLimit?.next?.distance_m ?? 0, 320, accuracy: 0.1)  // 35 -> 25 mph at 330 m
        XCTAssertEqual(s.features.map(\.type), ["level_crossing", "traffic_signals"])
        XCTAssertEqual(s.features.map(\.distance_m), [155, 320])
        XCTAssertEqual(s.restriction?.type, "maxheight"); XCTAssertEqual(s.restriction?.value, 3.5)
        XCTAssertEqual(s.restriction?.distance_m ?? 0, 100, accuracy: 0.1); XCTAssertNil(s.restriction?.blocks_vehicle)
        XCTAssertNil(s.maneuver)  // Main Street goes straight on at the signals: no turn
        XCTAssertNil(s.curve)     // the curve is still open at the end of what is known
    }

    func testRouteModeTurnAndStopSignAhead() throws {
        let s = try drive(["0-1", "1-2", "2-3", "3-6", "6-7"], [("0-1", 10)])[0]
        XCTAssertEqual(s.mode, "route")
        let m = try XCTUnwrap(s.maneuver)  // the route turns right onto Side Street at the signals
        XCTAssertEqual(m.distance_m, 320, accuracy: 0.1); XCTAssertEqual(m.direction, "right"); XCTAssertEqual(m.turn_angle_deg, 90, accuracy: 15)
        XCTAssertEqual(m.control, "traffic_signals"); XCTAssertEqual(m.lane_indices, [1]); XCTAssertGreaterThanOrEqual(m.probability, 0.9)
        XCTAssertEqual(s.features.map(\.type), ["level_crossing", "traffic_signals", "stop"])  // the stop sign at the end of Side Street, 430 m
        XCTAssertEqual(s.features.last?.distance_m ?? 0, 430, accuracy: 0.1)
        XCTAssertNil(s.speedLimit?.next?.value)  // Side Street has no posted limit: the badge goes away
        XCTAssertNotNil(s.speedLimit?.next)
    }

    func testLimitChangeAndCurveAdvisoryAlongTheRoad() throws {
        let s = try drive(nil, [("0-1", 10), ("2-3", 50), ("3-4", 50), ("3-4", 100)])
        XCTAssertEqual(s[1].speedLimit?.value, 35)
        XCTAssertEqual(s[2].speedLimit?.value, 25); XCTAssertNil(s[2].speedLimit?.next)  // past the change; e45 is 25 mph too
        let c = try XCTUnwrap(s[2].curve)  // 50 m radius to the right: advisory sqrt(2 x 50) = 10 m/s, under 25 mph (11.2 m/s)
        XCTAssertEqual(c.direction, "right"); XCTAssertEqual(c.advisory_mps, 10, accuracy: 0.2); XCTAssertTrue(c.belowLimit)
        XCTAssertGreaterThan(c.distance_m, 0); XCTAssertLessThan(c.distance_m, 400)
        XCTAssertEqual(try XCTUnwrap(s[3].curve).distance_m, c.distance_m - 50, accuracy: 0.2)  // 50 m further on
    }

    func testGapAsksForResync() throws {
        let (f, e) = P.fixture()
        let h = try HorizonProfileTests.helper().horizon(f, cfg)
        var feed = AheadFeed()
        try feed.apply(h.update(fix: HorizonProfileTests.helper().fix(e["0-1"]!, 10)))
        _ = h.update(fix: HorizonProfileTests.helper().fix(e["0-1"]!, 20, 5))  // dropped
        XCTAssertThrowsError(try feed.apply(h.update(fix: HorizonProfileTests.helper().fix(e["0-1"]!, 30, 10))))
        let s = try feed.apply(h.resync())  // a reset recovers
        XCTAssertEqual(s.speedLimit?.value, 35)
    }

    // MARK: equivalence with route.speed_limits (Durham, graph format 1.2)

    /// Along routes on tests/regression/durham.graph, drive the horizon in route mode at 50 m steps and 1 m either side of every
    /// limit boundary, and compare the feed's limit with the route response's `speed_limits` (a gap there is `nil` here).
    func testSpeedLimitMatchesRouteSpeedLimits() throws {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression")
        let engine = try Engine(graphPath: root.appendingPathComponent("durham.graph").path)
        let trips = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("trips.json"))) as! [[String: Any]]
        let when = HorizonProfileTests.t0, iso = ISO8601DateFormatter().string(from: when)
        var routes = 0, samples = 0, withLimits = 0
        for t in trips where (t["expected"] as! [String: Any])["status"] as? String == "ok" && (t["request"] as! [String: Any])["vehicle"] == nil {
            var req = try JSONDecoder().decode(RouteRequest.self, from: JSONSerialization.data(withJSONObject: t["request"]!))
            req.departure_time = iso
            guard let r = engine.route(req).route, let ids = r.edge_ids, let off0 = r.start_offset_m, let limits = r.speed_limits, routes < 8 else { continue }
            routes += 1; withLimits += limits.isEmpty ? 0 : 1
            let g = engine.graph
            let starts = ids.indices.map { k in ids[..<k].reduce(-off0) { $0 + g.lengthM($1) } }  // route distance at the start of each edge
            var ds = stride(from: 5.0, to: r.distance_m - 5, by: 50).map { $0 }
            for l in limits { ds += [l.from_m - 1, l.from_m + 1, l.to_m - 1, l.to_m + 1] }
            ds = Array(Set(ds.filter { $0 > 1 && $0 < r.distance_m - 1 })).sorted()
            let h = Horizon(graph: g, config: HorizonConfig(ahead_m: 600, trailing_m: 100, sub_path_m: 100, min_probability: 0.5, max_depth: 1))
            var feed = AheadFeed()
            try feed.apply(h.setRoute(HorizonRoute(r)))
            for d in ds {
                let k = starts.lastIndex { $0 <= d }!
                let state = try feed.apply(h.update(fix: MatchedFix(edge: ids[k], edge_offset_m: min(d - starts[k], g.lengthM(ids[k]) - 0.05), speed_mps: 10, time: when)))
                let want = limits.first { $0.from_m <= d && d < $0.to_m }
                let got = state.speedLimit
                XCTAssertEqual(got?.value, want?.value, "\(t["name"]!) at \(d)")
                if let w = want { XCTAssertEqual(got?.unit, w.unit); XCTAssertEqual(got?.conditional, w.source == "maxspeed:conditional") }
                samples += 1
            }
            XCTAssertEqual(h.storeErrors, 0)
        }
        XCTAssertEqual(routes, 8); XCTAssertGreaterThan(withLimits, 5); XCTAssertGreaterThan(samples, 400)
        print("AHEAD equivalence: \(routes) routes, \(samples) samples")
    }

    /// `edge_ids` (route.md 1.6) is one connected chain of edges, also when legs are joined at a stop.
    func testRouteEdgeIdsJoinLegs() throws {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression")
        let engine = try Engine(graphPath: root.appendingPathComponent("durham.graph").path)
        var req = RouteRequest(origin: Coordinate(lat: 36.031, lon: -78.91), destination: Coordinate(lat: 35.955, lon: -78.899))
        let direct = try XCTUnwrap(engine.route(req).route), mid = direct.geometry.coordinates[direct.geometry.coordinates.count / 2]
        req.waypoints = [Coordinate(lat: mid[1], lon: mid[0])]
        let via = try XCTUnwrap(engine.route(req).route), g = engine.graph
        for r in [direct, via] {
            let ids = try XCTUnwrap(r.edge_ids)
            XCTAssertTrue(zip(ids, ids.dropFirst()).allSatisfy { g.target($0) == g.source($1) })
            XCTAssertEqual(ids.reduce(0) { $0 + g.lengthM($1) } - (r.start_offset_m ?? -1), r.distance_m, accuracy: g.lengthM(ids.last!) + 1)  // the last edge is partly used
        }
    }
}
