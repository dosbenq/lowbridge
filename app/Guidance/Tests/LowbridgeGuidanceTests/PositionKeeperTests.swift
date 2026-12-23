import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// NAV-17 (US-24): replays of a tunnel, an urban canyon and a parking-structure exit on the Durham to Raleigh route, through the
/// keeper, the tracker and the off-route detector the way `RouteModel.fix` and its dropout timer run them.
final class PositionKeeperTests: XCTestCase {
    static let route: Route = try! JSONDecoder().decode(Route.self, from: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/durham-raleigh.route.json")))
    static let line = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
    static let path = PolylinePath(line)

    struct Fix { var t: Double, p: GeoPoint, accuracy: Double }
    struct Result {
        var shown: [(t: Double, p: GeoPoint, approx: Bool)] = [], reroutes = 0, maxError_m = 0.0, used: [Double] = [], states: [Double: PositionKeeper.State] = [:]
    }

    /// One drive at `v` m/s from along = `from`. `fix(t, truth)` gives the fix the phone delivers at t, or nil for none.
    func run(seconds: Int, v: Double = 25, from: Double = 0, fix: (Double, GeoPoint) -> Fix?) -> Result {
        var keeper = PositionKeeper(), tracker = RouteTracker(route: Self.route, line: Self.line), off = OffRouteDetector(), r = Result()
        var estimate: GeoPoint?
        for s in 0..<seconds {
            let t = Double(s), truth = Self.path.point(at: from + v * t)!.point
            var point: GeoPoint?, approx = false
            if let f = fix(t, truth) {
                switch keeper.accept(lat: f.p.latitude, lon: f.p.longitude, speed_mps: v, course_deg: nil, accuracy_m: f.accuracy, t: t,
                                     expected: estimate.map { ($0.latitude, $0.longitude) }) {
                case .use: point = f.p; r.used.append(t)
                case .ignore: break
                }
            }
            if point == nil, let a = keeper.tick(now: t), let l = keeper.last {
                let base = Self.path.along(GeoPoint(latitude: l.lat, longitude: l.lon))
                point = Self.path.point(at: base + a.distance_m)?.point; approx = true
            } else if point == nil, keeper.state == .lost { point = estimate }
            if let p = point {
                estimate = p
                if let prog = tracker.update(p) { if off.record(offset_m: prog.offset_m) { r.reroutes += 1; off.reset() } }
                r.shown.append((t, p, approx))
                r.maxError_m = max(r.maxError_m, RouteTracker.meters(p, truth))
            }
            r.states[t] = keeper.state
        }
        return r
    }

    func testTunnelSixtySecondDropoutContinuesAtLastSpeedAndRecovers() {
        let r = run(seconds: 200) { t, p in (100..<160).contains(t) ? nil : Fix(t: t, p: p, accuracy: 8) }
        XCTAssertEqual(r.reroutes, 0)
        XCTAssertLessThan(r.maxError_m, 40)  // constant speed: dead reckoning along the route is nearly exact
        let during = r.shown.filter { $0.t >= 100 && $0.t < 160 }
        XCTAssertGreaterThanOrEqual(during.count, 56, "a position every second of the dropout, from the third second on")
        XCTAssertLessThanOrEqual(during.first?.t ?? 999, 103)
        XCTAssertTrue(during.allSatisfy(\.approx))
        XCTAssertEqual(r.states[130], .approximate); XCTAssertEqual(r.states[170], .live)
        XCTAssertTrue(r.used.contains(160), "the first fix after the tunnel is taken at once")
    }

    func testDropoutLongerThanTheCapHoldsThePositionAndDoesNotInventOne() {
        let r = run(seconds: 260) { t, p in (100..<200).contains(t) ? nil : Fix(t: t, p: p, accuracy: 8) }
        XCTAssertEqual(r.states[190], .lost)
        let held = r.shown.filter { $0.t > 180 && $0.t < 200 }.map(\.p)
        XCTAssertTrue(held.allSatisfy { $0 == held.first })  // stays where the last estimate put it
        // (past the cap the car may be a kilometre or more beyond the tracker's window: a reroute from where it really is is the right answer)
        XCTAssertTrue(r.used.contains(200))  // and picks up with the first fix after
    }

    func testUrbanCanyonJumpsAreIgnoredAndTheCarKeepsGoing() {
        // fixes with a good-looking accuracy that jump around 280 to 520 m off to the side for 20 s: multipath, not a turn
        let r = run(seconds: 160) { t, p in
            guard (100..<120).contains(t) else { return Fix(t: t, p: p, accuracy: 8) }
            func jitter(_ k: Double) -> Double { let x = sin(k * 12.9898 + t * 78.233) * 43758.5453; return x - x.rounded(.down) - 0.5 }  // -0.5...0.5, a new value each second
            return Fix(t: t, p: GeoPoint(latitude: p.latitude + (400 + 240 * jitter(1)) / 110_574, longitude: p.longitude + 240 * jitter(2) / 90_000), accuracy: 12 + (t - 100))
        }
        XCTAssertEqual(r.reroutes, 0)
        XCTAssertLessThan(r.maxError_m, 60)
        XCTAssertTrue(r.used.filter { (100..<120).contains($0) }.isEmpty)
    }

    func testBadAccuracyFixesAreNotUsed() {
        var k = PositionKeeper()
        XCTAssertEqual(k.accept(lat: 35.9, lon: -78.9, speed_mps: 10, course_deg: nil, accuracy_m: 150, t: 0), .ignore(.accuracy))
        XCTAssertEqual(k.accept(lat: 35.9, lon: -78.9, speed_mps: 10, course_deg: nil, accuracy_m: -1, t: 1), .ignore(.accuracy))
        XCTAssertEqual(k.accept(lat: 35.9, lon: -78.9, speed_mps: 10, course_deg: nil, accuracy_m: 20, t: 2), .use)
    }

    func testParkingStructureExitStartsWhenTheAccuracyIsGoodAndNeverReroutes() {
        // 40 s of 100 to 300 m accuracy and wandering positions at a walking pace out of a garage, then a clean drive
        let r = run(seconds: 140, v: 6) { t, p in
            if t < 40 { return Fix(t: t, p: GeoPoint(latitude: p.latitude + 80 * sin(t) / 110_574, longitude: p.longitude), accuracy: 120 + 4 * t) }
            return Fix(t: t, p: p, accuracy: 10)
        }
        XCTAssertEqual(r.reroutes, 0)
        XCTAssertEqual(r.used.first, 40)
        XCTAssertTrue(r.shown.filter { $0.t < 40 }.isEmpty, "no position is invented before the first good fix")
    }

    func testOneStrayFixAfterTheTunnelIsNotBelievedFourAgreeingOnesAre() {
        var k = PositionKeeper()
        for t in 0..<10 { XCTAssertEqual(k.accept(lat: 35.9, lon: -78.9 + Double(t) * 0.0002, speed_mps: 18, course_deg: nil, accuracy_m: 8, t: Double(t)), .use) }
        XCTAssertNotNil(k.tick(now: 20)); XCTAssertEqual(k.state, .approximate)
        let est = (lat: 35.9, lon: -78.9 + 0.0018 + 20 * 0.0002 * 0.8)
        XCTAssertEqual(k.accept(lat: 36.2, lon: -78.5, speed_mps: 18, course_deg: nil, accuracy_m: 10, t: 21, expected: est), .ignore(.unconfirmed))
        XCTAssertEqual(k.state, .approximate)
        XCTAssertEqual(k.accept(lat: 36.2, lon: -78.5001, speed_mps: 18, course_deg: nil, accuracy_m: 10, t: 22, expected: est), .ignore(.unconfirmed))
        XCTAssertEqual(k.accept(lat: 36.2, lon: -78.5002, speed_mps: 18, course_deg: nil, accuracy_m: 10, t: 23, expected: est), .ignore(.unconfirmed))
        XCTAssertEqual(k.accept(lat: 36.2, lon: -78.5003, speed_mps: 18, course_deg: nil, accuracy_m: 10, t: 24, expected: est), .use)  // it really is there
        XCTAssertEqual(k.state, .live)
    }

    func testAParkedCarIsNotDeadReckoned() {
        var k = PositionKeeper()
        _ = k.accept(lat: 35.9, lon: -78.9, speed_mps: 0.2, course_deg: nil, accuracy_m: 8, t: 0)
        XCTAssertNil(k.tick(now: 30)); XCTAssertEqual(k.state, .live)
    }

    func testPolylinePathAlongAndPoint() {
        let p = Self.path, d = 5000.0, q = p.point(at: d)!
        XCTAssertEqual(p.along(q.point), d, accuracy: 1)
        XCTAssertEqual(p.length_m, Self.route.distance_m, accuracy: Self.route.distance_m * 0.01)
    }
}
