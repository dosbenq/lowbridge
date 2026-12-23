import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-200 / NAV-2: a replayed drive with a synthetic jam or closure that appears ahead triggers exactly one reroute. The flow tiles are made
/// by `SyntheticFlow` and go through the real decoder and matcher; nothing leaves the machine.
final class TrafficRerouterTests: XCTestCase {
    static let engine = LiveTrafficTests.engine

    func request(_ traffic: TrafficOverlay? = nil, from o: Coordinate = Coordinate(lat: 35.945, lon: -78.87)) -> RouteRequest { Self.makeRequest(traffic, from: o) }
    static func makeRequest(_ traffic: TrafficOverlay? = nil, from o: Coordinate = Coordinate(lat: 35.945, lon: -78.87)) -> RouteRequest {
        var r = RouteRequest(origin: o, destination: Coordinate(lat: 36.04, lon: -78.899))
        r.options = RouteOptions(intersection_costs: true); r.traffic = traffic
        return r
    }

    func overlay(_ pieces: [SyntheticFlow.Piece]) -> TrafficOverlay {
        var ids = Set<TileID>()
        for p in pieces { for q in p.pts { ids.insert(.containing(lat: q.lat, lon: q.lon, z: 12)) } }
        let tiles = ids.sorted().map { ($0, SyntheticFlow.tile($0, SyntheticFlow.touching($0, pieces))) }
        return Self.engine.trafficOverlay(tiles: tiles, age_s: 0, observed_at: nil, source: "synthetic").0
    }

    /// Drives the trip at 1 s steps; from `appearsAt` the made-up condition exists and every refresh sees it.
    func drive(rel: Double, closed: Bool, from f: Double, to t: Double, appearsAt: Double, flaky: Bool = false, duration_s: Double = .infinity) -> (reroutes: [Double], final: Route, first: Route, rr: TrafficRerouter) {
        let first = Self.engine.route(request()).route!
        let pieces = SyntheticFlow.stretch(of: first, fromM: first.distance_m * f, toM: first.distance_m * t, rel: rel, closed: closed, id: "x")
        var cfg = TrafficRerouteConfig(); cfg.refresh_s = 20
        var rr = TrafficRerouter(config: cfg)
        var route = first
        var sim = RouteSimulator(route: route, line: route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) })
        var at: [Double] = []
        while let fix = sim.step() {
            let now = fix.t
            guard now >= appearsAt, rr.due(now: now) else { continue }
            if flaky && rr.checks + rr.misses > 0 && (rr.checks + rr.misses) % 2 == 1 { rr.missed(now: now, tiles: 0); continue }  // every other refresh gets no data
            let ov = overlay(pieces)
            rr.record(now: now, tiles: 4)
            let req = request(ov, from: Coordinate(lat: fix.point.latitude, lon: fix.point.longitude))
            guard let old = Self.engine.remaining(of: route, from: sim.distance_m, request: req), let new = Self.engine.route(req).route else { continue }
            let d = rr.decide(now: now, old: old, new: new, newClosed: new.traffic?.closed_edges ?? 0)
            if case .reroute = d {
                at.append(now); route = new
                sim.attach(route: new, line: new.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) })
            }
        }
        return (at, route, first, rr)
    }

    func testAClosureAheadTriggersExactlyOneRerouteAndTheNewRouteAvoidsIt() {
        let r = drive(rel: 0.05, closed: true, from: 0.45, to: 0.55, appearsAt: 30)
        XCTAssertEqual(r.reroutes.count, 1)
        XCTAssertGreaterThanOrEqual(r.reroutes.first ?? 0, 30)
        XCTAssertLessThan(r.reroutes.first ?? 999, 30 + 20 + 1, "found at the first refresh after it appeared")
        XCTAssertNotEqual(r.final.edge_ids, r.first.edge_ids)
        XCTAssertEqual(r.rr.reroutes, 1)
    }

    func testAJamAheadTriggersAtMostOneRerouteAndOnlyWhenItSavesTime() {
        let r = drive(rel: 0.1, closed: false, from: 0.3, to: 0.7, appearsAt: 30)
        XCTAssertEqual(r.reroutes.count, 1, "a 90% slowdown over 40% of the trip has a faster way round in Durham")
    }

    func testNothingHappensWithoutAConditionAndTheBudgetIsReported() {
        let r = drive(rel: 0.1, closed: false, from: 0.3, to: 0.7, appearsAt: 100_000)
        XCTAssertEqual(r.reroutes.count, 0); XCTAssertEqual(r.rr.checks, 0)
        var rr = TrafficRerouter()
        for i in 0..<5 { rr.record(now: Double(i) * 180, tiles: 6) }  // every 3 min, 6 tiles
        XCTAssertEqual(rr.tilesPerHour(), 30.0 / (720.0 / 3600), accuracy: 0.01)
    }

    func testARefreshThatGetsNoDataNeverFlipsTheRouteBackAndForth() {
        // A jam appears, the route changes once; from then on every other refresh fails (typical speeds, nothing decided) for the rest of
        // the drive. The route must not change again.
        let r = drive(rel: 0.1, closed: false, from: 0.3, to: 0.7, appearsAt: 30, flaky: true)
        XCTAssertEqual(r.reroutes.count, 1)
        XCTAssertGreaterThan(r.rr.misses, 0)
        XCTAssertNotEqual(r.final.edge_ids, r.first.edge_ids)
    }

    func testAfterAMissASavingNeedsTwoFreshRefreshesButAClosureDoesNot() {
        var rr = TrafficRerouter()
        let r = Self.engine.route(request()).route!
        func rem(_ s: Double, closed: Int = 0) -> RemainingTime { RemainingTime(duration_s: s, typical_s: s, closedAhead: closed, covered_m: 0) }
        var faster = r; faster.duration_s = 1000
        rr.missed(now: 0, tiles: 0)
        rr.record(now: 50, tiles: 4)
        XCTAssertEqual(rr.decide(now: 50, old: rem(1500), new: faster, newClosed: 0), .stay, "first fresh refresh after a miss: wait")
        rr.record(now: 100, tiles: 4)
        XCTAssertEqual(rr.decide(now: 100, old: rem(1500), new: faster, newClosed: 0), .reroute(saving_s: 500, closure: false), "second one: go")
        var rr2 = TrafficRerouter()
        rr2.missed(now: 0, tiles: 0); rr2.record(now: 50, tiles: 4)
        XCTAssertEqual(rr2.decide(now: 50, old: rem(900, closed: 1), new: faster, newClosed: 0), .reroute(saving_s: -100, closure: true), "a closure is taken at once")
    }

    func testDefaultRefreshIsInsideTheTilesMaxAge() {
        XCTAssertLessThan(TrafficRerouteConfig().refresh_s, 60)
    }

    func testDecisionRules() {
        var rr = TrafficRerouter()
        let r = Self.engine.route(request()).route!
        func rem(_ s: Double, closed: Int = 0) -> RemainingTime { RemainingTime(duration_s: s, typical_s: s, closedAhead: closed, covered_m: 0) }
        var faster = r; faster.duration_s = 1000
        XCTAssertEqual(rr.decide(now: 0, old: rem(1100), new: faster, newClosed: 0), .stay, "saves 100 s: under 2 min")
        XCTAssertEqual(rr.decide(now: 0, old: rem(1300), new: faster, newClosed: 0), .reroute(saving_s: 300, closure: false))
        XCTAssertEqual(rr.decide(now: 100, old: rem(2000), new: faster, newClosed: 0), .stay, "cooling down")
        let d = rr.decide(now: 400, old: rem(900, closed: 2), new: faster, newClosed: 0)
        XCTAssertEqual(d, .reroute(saving_s: -100, closure: true), "a closure ahead is taken even when the way round is longer")
        XCTAssertNotNil(d.prompt)
    }
}

final class FixtureTrafficTests: XCTestCase {
    func testSpecParsingAndTheClosureAppearsAfterItsDelay() async {
        XCTAssertNil(FixtureTraffic.Spec("nonsense"))
        let spec = FixtureTraffic.Spec("jam=0.2:0.6:35,closure=0.5:0.6:90")!
        XCTAssertEqual(spec.jam?.pct, 35); XCTAssertEqual(spec.closure?.after_s, 90)
        final class Clock: @unchecked Sendable { var t = 100.0 }
        let c = Clock()
        let fx = FixtureTraffic(spec, clock: { c.t })
        let route = TrafficRerouterTests.engine.route(TrafficRerouterTests.makeRequest()).route!
        fx.arm(route: route)
        let lt = LiveTraffic(transport: fx.transport, clock: { c.t })
        let eng = TrafficRerouterTests.engine
        let o1 = await lt.overlay(for: route, engine: eng, key: "fixture")
        XCTAssertNotNil(o1); XCTAssertTrue((o1?.overlay.closed ?? []).isEmpty)
        XCTAssertGreaterThan(o1?.overlay.edges.count ?? 0, 0)
        fx.startDrive(); c.t += 100
        let o2 = await lt.overlay(for: route, engine: eng, key: "fixture")
        XCTAssertFalse((o2?.overlay.closed ?? []).isEmpty, "after 90 s of driving the closure is in the tiles")
    }
}
