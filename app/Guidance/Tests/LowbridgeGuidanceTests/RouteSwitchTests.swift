import XCTest
@testable import LowbridgeGuidance

/// NAV-1b: when the whole route may replace the first stretch of a trip while driving.
final class RouteSwitchTests: XCTestCase {
    /// A place `east` and `north` metres from a corner in Denver.
    func p(_ east: Double, _ north: Double) -> GeoPoint { GeoPoint(latitude: 39.74 + north / 110_574, longitude: -104.99 + east / (111_320 * cos(39.74 * .pi / 180))) }
    /// 5 km east; and the same as far as `at`, then north.
    var early: [GeoPoint] { stride(from: 0.0, through: 5000, by: 100).map { p($0, 0) } }
    func parting(at m: Double) -> [GeoPoint] { [p(-500, 0), p(m, 0), p(m, 4000)] }
    func decide(_ whole: [GeoPoint], car: Double = 1000, _ speed: Double) -> RouteSwitch.Decision {
        RouteSwitch.decide(early: early, whole: whole, car: p(car, 0), along_m: car, speed_mps: speed)
    }
    let city = 13.4, highway = 31.3  // 30 and 70 mph

    func testTheLongerOfDistanceAndTimeCounts() {
        XCTAssertEqual(RouteSwitch.needed(speed_mps: 0), 300); XCTAssertEqual(RouteSwitch.needed(speed_mps: 8), 300)
        XCTAssertEqual(RouteSwitch.needed(speed_mps: city), 335, accuracy: 1); XCTAssertEqual(RouteSwitch.needed(speed_mps: highway), 782.5, accuracy: 1)
    }

    func testInTheCity() {
        for d in [20.0, 150, 310] {
            guard case .wait(let m) = decide(parting(at: 1000 + d), city) else { XCTFail("a turn in \(d) m"); continue }
            XCTAssertEqual(m, d, accuracy: 25)
        }
        XCTAssertEqual(decide(parting(at: 1000 + 380), city), .now)
        XCTAssertEqual(decide(parting(at: 1000 + 320), 0), .now, "standing still, 300 m are enough")
    }

    func testOnTheHighway() {
        for d in [150.0, 380, 740] {
            guard case .wait(let m) = decide(parting(at: 1000 + d), highway) else { XCTFail("an exit in \(d) m"); continue }
            XCTAssertEqual(m, d, accuracy: 25)
        }
        XCTAssertEqual(decide(parting(at: 1000 + 830), highway), .now)
    }

    func testTheSameWay() {
        XCTAssertEqual(decide(early, highway), .now)
        // near the end of the early route, which the whole one goes on from
        XCTAssertEqual(decide([p(0, 0), p(9000, 0)], car: 4900, highway), .now)
        // drawn with other points
        XCTAssertEqual(decide([p(-20, 0), p(777, 1), p(1234, -1), p(6000, 0)], highway), .now)
    }

    func testPastThePartingOrTheOtherWayRound() {
        XCTAssertEqual(decide(parting(at: 800), city), .elsewhere, "the turn is 200 m behind the car")
        XCTAssertEqual(decide(early.reversed(), city), .elsewhere, "the same road, the other way")
        XCTAssertEqual(decide([p(1000, 60), p(5000, 60)], city), .elsewhere, "a street beside it")
        XCTAssertEqual(decide([], city), .elsewhere); XCTAssertEqual(RouteSwitch.decide(early: [], whole: early, car: p(0, 0), along_m: 0, speed_mps: 0), .elsewhere)
    }

    /// A line that crosses itself: the car is where it has got to, not where it was before.
    func testALoop() {
        let loop = [p(0, 0), p(2000, 0), p(2000, 1000), p(1000, 1000), p(1000, -2000)]  // passes (1000, 0) again after 5 km
        let north = [p(0, 0), p(1100, 0), p(1100, 3000)]
        XCTAssertEqual(RouteSwitch.decide(early: loop, whole: loop, car: p(1000, 0), along_m: 5000, speed_mps: city), .now)
        XCTAssertEqual(RouteSwitch.decide(early: loop, whole: north, car: p(1000, 0), along_m: 5000, speed_mps: city), .elsewhere)
        guard case .wait = RouteSwitch.decide(early: loop, whole: north, car: p(1000, 0), along_m: 1000, speed_mps: city) else { return XCTFail("the first time past") }
    }

    /// Driven through: once a second from 2 km before the parting, at both speeds. It never switches with less than the rule, and then asks for a new route.
    func testADriveUpToTheParting() {
        for v in [city, highway] {
            var seen: [RouteSwitch.Decision] = []
            for x in stride(from: 1000.0, through: 3300, by: v) {
                let d = decide(parting(at: 3000), car: x, v)
                if d == .now { XCTAssertGreaterThanOrEqual(3000 - x, RouteSwitch.needed(speed_mps: v) - 25) }
                if case .wait = d { XCTAssertLessThan(3000 - x, RouteSwitch.needed(speed_mps: v) + 25) }
                if d == .elsewhere { XCTAssertGreaterThan(x, 2985) }
                if seen.last.map({ "\($0)".prefix(4) != "\(d)".prefix(4) }) ?? true { seen.append(d) }
            }
            XCTAssertEqual(seen.count, 3, "now, wait, elsewhere at \(v) m/s"); XCTAssertEqual(seen.last, .elsewhere)
        }
    }

    func testWaitsBetweenTries() {
        var r = RestRetry()
        XCTAssertEqual([r.wait_s(after: .noConnection), r.wait_s(after: .noConnection)], [15, 15])
        XCTAssertEqual((0..<6).map { _ in r.wait_s(after: .refused) }, [30, 60, 120, 240, 300, 300])
        XCTAssertEqual(r.wait_s(after: .noConnection), 15)
    }
}
