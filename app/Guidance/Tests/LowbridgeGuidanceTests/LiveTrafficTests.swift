import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

struct Offline: Error {}

/// Counts calls; answers with fixed bytes and Cache-Control, or fails.
final class StubTransport: @unchecked Sendable {
    let lock = NSLock()
    var calls = 0, keys: Set<String> = []
    var fail = false, cacheControl: String? = "public, max-age=60"
    var transport: LiveTraffic.Transport {
        { [self] _, key in
            try lock.withLock {
                calls += 1; keys.insert(key)
                if fail { throw Offline() }
                return (Data([0x1A, 0x00]), cacheControl)  // an empty layer: decodes to no pieces
            }
        }
    }
}

final class Clock: @unchecked Sendable { var t = 1_000_000.0; var now: @Sendable () -> Double { { [self] in t } } }

final class LiveTrafficTests: XCTestCase {
    static let engine: Engine = {
        let g = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression/durham.graph")
        let e = try! Engine(graphPath: g.path); e.prepare(); return e
    }()
    func route(_ traffic: TrafficOverlay? = nil) -> Route { Self.makeRoute(traffic) }
    static func makeRoute(_ traffic: TrafficOverlay? = nil) -> Route {
        var r = RouteRequest(origin: Coordinate(lat: 36.0255, lon: -78.9105), destination: Coordinate(lat: 35.9785, lon: -78.8985))
        r.options = RouteOptions(intersection_costs: true); r.traffic = traffic
        return Self.engine.route(r).route!
    }

    func testMaxAge() {
        XCTAssertEqual(LiveTraffic.maxAge("public, max-age=60"), 60)
        XCTAssertEqual(LiveTraffic.maxAge("max-age = 30, must-revalidate"), 30)
        XCTAssertEqual(LiveTraffic.maxAge(nil), 0)
        XCTAssertEqual(LiveTraffic.maxAge("no-store, max-age=60"), 0)
        XCTAssertEqual(LiveTraffic.maxAge("no-cache"), 0)
        XCTAssertEqual(LiveTraffic.maxAge("private"), 0)
    }

    func testNoKeyNoRequest() async {
        let s = StubTransport(), lt = LiveTraffic(transport: s.transport)
        for k in [nil, ""] as [String?] { let o = await lt.overlay(for: route(), engine: Self.engine, key: k); XCTAssertNil(o) }
        XCTAssertEqual(s.calls, 0)
        let n = await lt.requests
        XCTAssertEqual(n, 0)
    }

    func testCacheHonoursMaxAgeAndNothingOutlivesIt() async {
        let s = StubTransport(), c = Clock(), lt = LiveTraffic(transport: s.transport, clock: c.now)
        let ids = Engine.corridorTiles(route: route())
        _ = await lt.tiles(ids, key: "k")
        XCTAssertEqual(s.calls, ids.count)
        c.t += 59; _ = await lt.tiles(ids, key: "k")
        XCTAssertEqual(s.calls, ids.count)          // within max-age: served from memory
        c.t += 2; _ = await lt.tiles(ids, key: "k")
        XCTAssertEqual(s.calls, 2 * ids.count)      // expired: fetched again
        s.cacheControl = "no-store"; c.t += 61
        _ = await lt.tiles(ids, key: "k")
        let kept = await lt.cachedTiles
        XCTAssertEqual(kept, 0)                     // not cacheable: not kept at all
        XCTAssertEqual(s.keys, ["k"])
    }

    func testFailureMeansTypicalSpeeds() async {
        let s = StubTransport(); s.fail = true
        let lt = LiveTraffic(transport: s.transport)
        let o = await lt.overlay(for: route(), engine: Self.engine, key: "k")
        XCTAssertNil(o)
        XCTAssertGreaterThan(s.calls, 0)
        // Empty tiles (nothing matched): also typical speeds.
        let ok = StubTransport(), lt2 = LiveTraffic(transport: ok.transport)
        let o2 = await lt2.overlay(for: route(), engine: Self.engine, key: "k")
        XCTAssertNil(o2)
    }

    func testDelayAheadFollowsTheProfileAndFades() throws {
        let plain = route(), g = Self.engine.graph
        // Half speed on every road in the northern half of the trip (it runs north to south), so no way round it.
        let midLat = (36.0255 + 35.9785) / 2
        let north = (0..<g.edgeCount).filter { g.coord(node: g.source($0)).lat > midLat }.map { [$0, 50] }
        let r = route(TrafficOverlay(edges: north, age_s: 0))
        let tr = try XCTUnwrap(r.traffic)
        let d = try XCTUnwrap(TrafficDelay(route: r, requestedAt: 0))
        let typical = r.maneuvers.reduce(0) { $0 + $1.duration_s }
        // At the start, the whole delay is ahead: arrival = typical + delay, counted once.
        XCTAssertEqual(d.ahead(remaining_s: typical, age_s: 0), tr.delay_s, accuracy: 0.01)
        var e = ArrivalEstimator(); e.traffic = { d.ahead(remaining_s: $0, age_s: 0) }
        XCTAssertEqual(e.update(remaining_s: typical, at: 0), typical + tr.delay_s, accuracy: 0.01)
        // Halfway the slowed first half is behind (most of the delay passed); at the end nothing is left.
        XCTAssertLessThan(d.ahead(remaining_s: typical * 0.4, age_s: 0), tr.delay_s * 0.3)
        XCTAssertEqual(d.ahead(remaining_s: 0, age_s: 0), 0, accuracy: 0.01)
        // Fades with age: half at 20 min, none at 30.
        XCTAssertEqual(d.ahead(remaining_s: typical, age_s: 1200), tr.delay_s / 2, accuracy: 0.01)
        XCTAssertEqual(d.ahead(remaining_s: typical, age_s: 1800), 0)
        XCTAssertNil(TrafficDelay(route: plain, requestedAt: 0))
    }
}
