import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// NAV-23b: rerouting follows the tiles' max-age. The overlay and the ETA delay end with it; refresh needs a moving car.
final class TrafficExpiryTests: XCTestCase {
    func testTheOverlayIsSentOnlyWithinMaxAgeAndWithItsAgeUpToDate() {
        let o = TrafficOverlay(edges: [[1, 50]], age_s: 0)
        let a = TrafficExpiry.current(o, observed: 1000, expires: 1060, now: 1030)
        XCTAssertEqual(a?.age_s, 30)
        XCTAssertNil(TrafficExpiry.current(o, observed: 1000, expires: 1060, now: 1060))
        XCTAssertNil(TrafficExpiry.current(o, observed: 1000, expires: 1060, now: 5000))
    }

    func testTheDelayInTheArrivalTimeEndsWithMaxAge() throws {
        let t = LiveTrafficTests()
        let g = LiveTrafficTests.engine.graph, midLat = (36.0255 + 35.9785) / 2
        let north = (0..<g.edgeCount).filter { g.coord(node: g.source($0)).lat > midLat }.map { [$0, 50] }
        let r = t.route(TrafficOverlay(edges: north, age_s: 0))
        let typical = r.maneuvers.reduce(0) { $0 + $1.duration_s }
        let d = try XCTUnwrap(TrafficDelay(route: r, requestedAt: 1000, expiresAt: 1060))
        final class Now: @unchecked Sendable { var t = 1000.0 }
        let n = Now(), hook = d.hook(now: { n.t })
        XCTAssertGreaterThan(hook(typical), 0)
        n.t = 1059; XCTAssertGreaterThan(hook(typical), 0)
        n.t = 1060; XCTAssertEqual(hook(typical), 0, "typical speeds from the moment max-age ends")
        XCTAssertNil(TrafficDelay(route: r, requestedAt: 1061, expiresAt: 1060), "already expired: no delay at all")
    }

    func testOverlayReportsWhenTheFirstTileExpires() async throws {
        let c = Clock(), fx = FixtureTraffic(FixtureTraffic.Spec("jam=0.2:0.6:35")!, clock: c.now)
        let t = LiveTrafficTests()
        let route = t.route()
        fx.arm(route: route)
        let lt = LiveTraffic(transport: { id, k in
            let (d, _) = try await fx.transport(id, k); return (d, "public, max-age=60")
        }, clock: c.now)
        let o = await lt.overlay(for: route, engine: LiveTrafficTests.engine, key: "k")
        let got = try XCTUnwrap(o)
        XCTAssertEqual(got.expires, c.t + 60, accuracy: 0.001)
    }

    func testRefreshNeedsAMovingCar() {
        var g = TrafficRefreshGate()
        XCTAssertTrue(g.moving(now: 0), "no history: the first refresh is not held back")
        g.note(along_m: 0, now: 0); g.note(along_m: 5, now: 30)
        XCTAssertTrue(g.moving(now: 30), "less than a minute of history")
        for s in stride(from: 32.0, through: 200, by: 2) { g.note(along_m: 5, now: s) }  // stopped
        XCTAssertFalse(g.moving(now: 200))
        for s in stride(from: 202.0, through: 300, by: 2) { g.note(along_m: 5 + (s - 200) * 10, now: s) }  // 10 m/s
        XCTAssertTrue(g.moving(now: 300))
    }
}
