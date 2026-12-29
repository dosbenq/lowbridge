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
        var cfg = TrafficRerouteConfig(); cfg.refresh_s = 20; cfg.automatic = true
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
        var rr = Self.automatic()
        let r = Self.engine.route(request()).route!
        func rem(_ s: Double, closed: Int = 0) -> RemainingTime { RemainingTime(duration_s: s, typical_s: s, closedAhead: closed, covered_m: 0) }
        var faster = r; faster.duration_s = 1000
        rr.missed(now: 0, tiles: 0)
        rr.record(now: 50, tiles: 4)
        XCTAssertEqual(rr.decide(now: 50, old: rem(1500), new: faster, newClosed: 0), .stay, "first fresh refresh after a miss: wait")
        rr.record(now: 100, tiles: 4)
        XCTAssertEqual(rr.decide(now: 100, old: rem(1500), new: faster, newClosed: 0), .reroute(saving_s: 500, closure: false), "second one: go")
        var rr2 = Self.automatic()
        rr2.missed(now: 0, tiles: 0); rr2.record(now: 50, tiles: 4)
        XCTAssertEqual(rr2.decide(now: 50, old: rem(900, closed: 1), new: faster, newClosed: 0), .reroute(saving_s: -100, closure: true), "a closure is taken at once")
    }

    func testDefaultRefreshIsInsideTheTilesMaxAge() {
        XCTAssertLessThan(TrafficRerouteConfig().refresh_s, 60)
    }

    static func automatic() -> TrafficRerouter {
        var c = TrafficRerouteConfig(); c.automatic = true
        return TrafficRerouter(config: c)
    }

    func testByDefaultASavingIsOfferedAndAClosureIsTaken() {
        var rr = TrafficRerouter()
        let r = Self.engine.route(request()).route!
        func rem(_ s: Double, closed: Int = 0) -> RemainingTime { RemainingTime(duration_s: s, typical_s: s, closedAhead: closed, covered_m: 0) }
        var faster = r; faster.duration_s = 1000
        let d = rr.decide(now: 0, old: rem(1300), new: faster, newClosed: 0)
        XCTAssertEqual(d, .offer(saving_s: 300))
        XCTAssertEqual(d.prompt, "There's a faster route, saving 5 minutes. Tap Switch to take it.")
        XCTAssertNil(rr.offer, "deciding puts nothing up")
        XCTAssertEqual(rr.reroutes, 0)
        XCTAssertTrue(rr.propose(saving_s: 300, forkAhead_m: 1000, remaining_m: 9000, speed_mps: 15, now: 0))
        XCTAssertEqual(rr.offer, FasterRouteOffer(saving_s: 300, forkRemaining_m: 8000, shown: 0, until: 12))
        XCTAssertEqual(rr.decide(now: 10, old: rem(1300, closed: 1), new: faster, newClosed: 0), .reroute(saving_s: 300, closure: true))
        XCTAssertNil(rr.offer, "a closure replaces the question")
    }

    func testNoAnswerKeepsTheRouteAndTheSameOfferIsNotRepeated() {
        var rr = TrafficRerouter()
        let r = Self.engine.route(request()).route!
        func rem(_ s: Double, closed: Int = 0) -> RemainingTime { RemainingTime(duration_s: s, typical_s: s, closedAhead: closed, covered_m: 0) }
        var faster = r; faster.duration_s = 1000
        XCTAssertTrue(rr.propose(saving_s: 300, forkAhead_m: 5000, remaining_m: 9000, speed_mps: 15, now: 0))
        XCTAssertFalse(rr.expire(now: 11, remaining_m: 8600, speed_mps: 15))
        XCTAssertTrue(rr.expire(now: 12, remaining_m: 8600, speed_mps: 15))
        XCTAssertNil(rr.offer)
        XCTAssertFalse(rr.accept(now: 13), "too late: nothing to take")
        XCTAssertEqual(rr.reroutes, 0)
        XCTAssertEqual(rr.decide(now: 100, old: rem(1900), new: faster, newClosed: 0), .stay, "nothing for five minutes")
        XCTAssertEqual(rr.decide(now: 400, old: rem(1300), new: faster, newClosed: 0), .stay, "the same saving again")
        XCTAssertEqual(rr.decide(now: 400, old: rem(1450), new: faster, newClosed: 0), .offer(saving_s: 450), "much more to gain")
        XCTAssertEqual(rr.decide(now: 1300, old: rem(1300), new: faster, newClosed: 0), .offer(saving_s: 300), "forgotten after 20 minutes")
        XCTAssertEqual(rr.decide(now: 100, old: rem(900, closed: 1), new: faster, newClosed: 0), .reroute(saving_s: -100, closure: true), "a no does not hold back a closure")
    }

    func testAnOfferNeedsTimeToDecideAndEndsAtTheFork() {
        var rr = TrafficRerouter()
        XCTAssertFalse(rr.propose(saving_s: 300, forkAhead_m: 200, remaining_m: 9000, speed_mps: 0, now: 0), "under 250 m")
        XCTAssertFalse(rr.propose(saving_s: 300, forkAhead_m: 500, remaining_m: 9000, speed_mps: 30, now: 0), "under 20 s at highway speed")
        XCTAssertNil(rr.offer)
        XCTAssertTrue(rr.propose(saving_s: 300, forkAhead_m: 700, remaining_m: 9000, speed_mps: 30, now: 0))
        XCTAssertTrue(rr.propose(saving_s: 360, forkAhead_m: 650, remaining_m: 8950, speed_mps: 30, now: 2))
        XCTAssertEqual(rr.offer, FasterRouteOffer(saving_s: 360, forkRemaining_m: 8300, shown: 0, until: 12), "an update keeps the clock")
        XCTAssertFalse(rr.expire(now: 4, remaining_m: 8500, speed_mps: 30), "200 m to go")
        XCTAssertTrue(rr.expire(now: 6, remaining_m: 8440, speed_mps: 30), "under 5 s from the fork")
    }

    func testSwitchStartsTheCooldown() {
        var rr = TrafficRerouter()
        let r = Self.engine.route(request()).route!
        func rem(_ s: Double) -> RemainingTime { RemainingTime(duration_s: s, typical_s: s, closedAhead: 0, covered_m: 0) }
        var faster = r; faster.duration_s = 1000
        XCTAssertTrue(rr.propose(saving_s: 300, forkAhead_m: 1000, remaining_m: 9000, speed_mps: 15, now: 0))
        XCTAssertTrue(rr.accept(now: 5))
        XCTAssertEqual(rr.reroutes, 1)
        XCTAssertNil(rr.offer)
        XCTAssertEqual(rr.decide(now: 100, old: rem(2000), new: faster, newClosed: 0), .stay, "cooling down")
    }

    func testForkAndNameOfTheOtherWay() {
        // Straight east, then the new route turns north 1 km on.
        func p(_ east_m: Double, _ north_m: Double) -> [Double] { [-78.9 + east_m / (111_195 * cos(36 * .pi / 180)), 36 + north_m / 111_195] }
        let old = [p(0, 0), p(500, 0), p(1000, 0), p(2000, 0), p(3000, 0)]
        let new = [p(300, 0), p(500, 0), p(1000, 0), p(1000, 500), p(3000, 500), p(3000, 0)]
        XCTAssertEqual(RouteFork.ahead_m(old: old, from_m: 300, new: new) ?? -1, 700, accuracy: 5)
        XCTAssertNil(RouteFork.ahead_m(old: old, from_m: 300, new: [p(300, 0), p(1000, 0), p(2000, 0), p(3000, 0)]), "the same road to the end")
        // the old route goes out 100 m and back before carrying on; the new one cuts that off
        let loop = [p(0, 0), p(1000, 0), p(1000, 100), p(1000, 0), p(2000, 0)]
        XCTAssertEqual(RouteFork.ahead_m(old: loop, from_m: 0, new: [p(0, 0), p(1000, 0), p(1500, 0), p(2000, 0)]) ?? -1, 1000, accuracy: 5)

        // a real pair in Durham: the planned route and the way round a closure on it
        let first = Self.engine.route(request()).route!
        let pieces = SyntheticFlow.stretch(of: first, fromM: first.distance_m * 0.45, toM: first.distance_m * 0.55, rel: 0.05, closed: true, id: "x")
        let round = Self.engine.route(request(overlay(pieces))).route!
        let fork = RouteFork.ahead_m(old: first.geometry.coordinates, from_m: 0, new: round.geometry.coordinates)
        XCTAssertNotNil(fork)
        XCTAssertGreaterThan(fork ?? 0, 0)
        XCTAssertLessThan(fork ?? .infinity, first.distance_m * 0.46, "it leaves before the closed part")
        XCTAssertNil(RouteFork.ahead_m(old: first.geometry.coordinates, from_m: 0, new: first.geometry.coordinates))
        let via = RouteFork.via(new: round, old: first.geometry.coordinates, fork_m: fork ?? 0)
        print("FORK", fork ?? -1, "of", first.distance_m, "via", via ?? "nil")
    }

    func testDecisionRules() {
        var rr = Self.automatic()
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

    func testARouteChosenSlowerIsNotUndoneByWhatItWasChosenWith() {
        var rr = Self.automatic()
        let r = Self.engine.route(request()).route!
        func rem(_ s: Double, closed: Int = 0) -> RemainingTime { RemainingTime(duration_s: s, typical_s: s, closedAhead: closed, covered_m: 0) }
        var faster = r; faster.duration_s = 1000
        XCTAssertEqual(rr.decide(now: 0, old: rem(1300), new: faster, newClosed: 0, accepted_s: 240), .stay, "the usual way was 4 min slower to begin with")
        XCTAssertEqual(rr.decide(now: 100, old: rem(1500), new: faster, newClosed: 0, accepted_s: 240), .reroute(saving_s: 500, closure: false))
        XCTAssertEqual(rr.decide(now: 1000, old: rem(900, closed: 1), new: faster, newClosed: 0, accepted_s: 240), .reroute(saving_s: -100, closure: true))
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
