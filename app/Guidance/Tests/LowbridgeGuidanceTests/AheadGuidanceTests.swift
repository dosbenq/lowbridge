import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeEngine  // RoadMatch's memberwise init
@testable import LowbridgeGuidance

/// LB-047 in the guidance loop: a drive on the committed Durham graph, matched like the app does, with and without the route.
final class AheadGuidanceTests: XCTestCase {
    func testDriveWithAndWithoutRoute() throws {
        let graph = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression/durham.graph")
        let engine = try Engine(graphPath: graph.path)
        let r = try XCTUnwrap(engine.route(RouteRequest(origin: Coordinate(lat: 36.031, lon: -78.91), destination: Coordinate(lat: 35.955, lon: -78.899))).route)
        XCTAssertNotNil(r.edge_ids)
        let pts = r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        var tracker = MatchedRouteTracker(route: r, line: pts, matcher: engine.makeMatcher())
        let withRoute = AheadGuidance(graph: engine.graph), free = AheadGuidance(graph: engine.graph)
        var agree = 0, n = 0, sawFeature = false
        var at = 0.0, k = 0
        while at < r.distance_m - 30 {
            // the point `at` metres along the polyline, driving at 20 m/s
            var d = 0.0, i = 0
            while i < pts.count - 2, d + RouteTracker.meters(pts[i], pts[i + 1]) < at { d += RouteTracker.meters(pts[i], pts[i + 1]); i += 1 }
            let t = (at - d) / max(RouteTracker.meters(pts[i], pts[i + 1]), 1e-6)
            let p = GeoPoint(latitude: pts[i].latitude + t * (pts[i + 1].latitude - pts[i].latitude), longitude: pts[i].longitude + t * (pts[i + 1].longitude - pts[i].longitude))
            let fix = GPSFix(lat: p.latitude, lon: p.longitude, course_deg: RouteTracker.bearing(pts[i], pts[i + 1]), speed_mps: 20, time_s: 1e8 + Double(k))
            if let m = tracker.update(fix) {
                withRoute.update(route: r, routeID: 1, vehicle: nil, fix: fix, road: m.road)
                free.update(route: nil, routeID: 1, vehicle: nil, fix: fix, road: m.road)
                let want = r.speed_limits?.first { $0.from_m <= at && at < $0.to_m }?.value
                n += 1; agree += withRoute.state.speedLimit?.value == want ? 1 : 0
                sawFeature = sawFeature || !withRoute.state.features.isEmpty
                XCTAssertEqual(withRoute.state.mode, "route"); XCTAssertEqual(free.state.mode, "free")
            }
            at += 20; k += 1
        }
        XCTAssertGreaterThan(n, 300)
        XCTAssertGreaterThan(Double(agree) / Double(n), 0.97, "the feed's limit follows route.speed_limits (matched position, so a fix near a boundary may differ)")
        XCTAssertTrue(sawFeature)
        XCTAssertEqual(withRoute.horizon.storeErrors, 0)
    }

    /// #171: the learned history reaches the horizon. A free drive on a road whose next junction goes straight on by the rules: with
    /// the driver's counts for another branch of that junction the feed's turn hint is that branch; once the history is cleared
    /// (the app passes an empty one) the horizon is rebuilt and the hint falls back to the rules. Without history nothing changes.
    func testLearnedHistoryDrivesTheJunctionHintAndClearFallsBack() throws {
        let graph = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression/durham.graph")
        let engine = try Engine(graphPath: graph.path), g = engine.graph
        let r = try XCTUnwrap(engine.route(RouteRequest(origin: Coordinate(lat: 36.031, lon: -78.91), destination: Coordinate(lat: 35.955, lon: -78.899))).route)
        let t0 = 1e8
        // Find, along the route's roads, a junction that goes straight on by the rules but has a turn the driver could learn.
        var found: (approach: Int, alt: HorizonBranch, junction: HorizonJunction)?
        for e in (r.edge_ids ?? []) where found == nil {
            let probe = Horizon(graph: g)
            _ = probe.update(fix: MatchedFix(edge: e, edge_offset_m: 0, speed_mps: 10, time: Date(timeIntervalSinceReferenceDate: t0)))
            guard let p = probe.store.mainPath else { continue }
            for j in p.junctions where j.offset_m < 300 {
                guard let cont = j.branches.first(where: { $0.continuation }), abs(cont.turn_angle_deg) < 15,
                      let a = p.edges.last(where: { $0.start_m < j.offset_m }),
                      let alt = j.branches.first(where: { !$0.continuation && $0.allowed && abs($0.turn_angle_deg) >= 60 && g.junctionChoice(from: a.edge, to: $0.edge) != nil })
                else { continue }
                found = (a.edge, alt, j); break
            }
        }
        let f = try XCTUnwrap(found, "no suitable junction on the Durham route")
        let approach = f.approach, len = g.lengthM(approach), frac = max(len - 25, 0) / len  // 25 m before the junction
        let p = g.shape(approach).first!  // placeholder point; the horizon reads the edge and offset, not the coordinates
        func road() -> RoadMatch { RoadMatch(edge: approach, frac: frac, lat: p.lat, lon: p.lon, bearing_deg: 0, distance_m: 0) }
        var n = 0
        func fix() -> GPSFix { n += 1; return GPSFix(lat: p.lat, lon: p.lon, course_deg: nil, speed_mps: 10, time_s: t0 + Double(n)) }
        var learned = DrivingHistory()
        let choice = try XCTUnwrap(g.junctionChoice(from: approach, to: f.alt.edge))
        for _ in 0..<10 { learned.record(choice) }

        let rules = AheadGuidance(graph: g), none = AheadGuidance(graph: g), learner = AheadGuidance(graph: g)
        rules.update(route: nil, routeID: 1, vehicle: nil, fix: fix(), road: road())
        none.update(route: nil, routeID: 1, vehicle: nil, fix: fix(), road: road(), history: DrivingHistory())
        XCTAssertEqual(rules.state, none.state, "an empty history changes nothing")
        let ruleHint = rules.state.maneuver
        XCTAssertFalse(ruleHint?.distance_m == f.junction.offset_m - 25 && ruleHint?.turn_angle_deg == f.alt.turn_angle_deg)

        learner.update(route: nil, routeID: 1, vehicle: nil, fix: fix(), road: road(), history: learned)
        let hint = try XCTUnwrap(learner.state.maneuver, "the learned turn is the continuation: a hint")
        XCTAssertEqual(hint.turn_angle_deg, f.alt.turn_angle_deg, accuracy: 1e-6)
        XCTAssertEqual(hint.distance_m, f.junction.offset_m - frac * len, accuracy: 1)
        XCTAssertGreaterThan(hint.probability, 0.5)

        // The driver clears the history: the next fix is given none, and the hint is the rules' again.
        learner.update(route: nil, routeID: 1, vehicle: nil, fix: fix(), road: road(), history: DrivingHistory())
        XCTAssertEqual(learner.state.maneuver, rules.state.maneuver)
        XCTAssertEqual(learner.horizon.storeErrors, 0)
        // ... and nil (no history at all) is the same.
        learner.update(route: nil, routeID: 1, vehicle: nil, fix: fix(), road: road(), history: nil)
        XCTAssertEqual(learner.state.maneuver, rules.state.maneuver)
    }

    /// Per-fix cost on a Mac, opt-in: LOWBRIDGE_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter testPerFixCost (from app/Guidance).
    func testPerFixCost() throws {
        guard ProcessInfo.processInfo.environment["LOWBRIDGE_BENCH"] != nil else { throw XCTSkip("set LOWBRIDGE_BENCH=1") }
        let graph = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression/durham.graph")
        let engine = try Engine(graphPath: ProcessInfo.processInfo.environment["LOWBRIDGE_GRAPH"] ?? graph.path), g = engine.graph  // LOWBRIDGE_GRAPH: the NC graph
        let r = try XCTUnwrap(engine.route(RouteRequest(origin: Coordinate(lat: 36.031, lon: -78.91), destination: Coordinate(lat: 35.955, lon: -78.899))).route)
        let ids = r.edge_ids!, starts = ids.indices.map { k in ids[..<k].reduce(-(r.start_offset_m ?? 0)) { $0 + g.lengthM($1) } }
        for route in [true, false] {
            let h = Horizon(graph: g); var feed = AheadFeed(); var tp = 0.0, tf = 0.0, n = 0
            if route { try feed.apply(h.setRoute(HorizonRoute(r))) }
            var d = 5.0
            while d < r.distance_m - 20 {  // 10 m steps (1 s at 36 km/h)
                let k = starts.lastIndex { $0 <= d }!
                let fix = MatchedFix(edge: ids[k], edge_offset_m: min(d - starts[k], g.lengthM(ids[k]) - 0.05), speed_mps: 10, time: Date(timeIntervalSince1970: 1_797_400_000))
                let t0 = DispatchTime.now().uptimeNanoseconds
                let msgs = h.update(fix: fix)
                let t1 = DispatchTime.now().uptimeNanoseconds
                try feed.apply(msgs)
                let t2 = DispatchTime.now().uptimeNanoseconds
                tp += Double(t1 - t0); tf += Double(t2 - t1); n += 1; d += 10
            }
            print(String(format: "AHEAD cost %@: %d fixes, provider %.3f ms/fix, feed (store + state) %.3f ms/fix", route ? "route" : "free", n, tp / 1e6 / Double(n), tf / 1e6 / Double(n)))
        }
    }
}
