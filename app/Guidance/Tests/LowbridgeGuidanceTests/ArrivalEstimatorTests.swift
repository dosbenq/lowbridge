import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class ArrivalEstimatorTests: XCTestCase {
    /// Drives `seconds` at `pace` seconds of real time per model second from `remaining`, one fix a second.
    func drive(_ e: inout ArrivalEstimator, from t0: Double, remaining: Double, pace: Double, seconds: Int) -> (t: Double, remaining: Double) {
        var t = t0, r = remaining
        for _ in 0..<seconds { t += 1; r -= 1 / pace; e.update(remaining_s: r, at: t) }
        return (t, r)
    }

    func testOnPaceStaysPut() {
        var e = ArrivalEstimator()
        e.update(remaining_s: 1000, at: 0)
        _ = drive(&e, from: 0, remaining: 1000, pace: 1, seconds: 300)
        XCTAssertEqual(e.arrival!, 1000, accuracy: 15)  // the prior and the 60 s of window bias nothing at pace 1
        XCTAssertEqual(e.factor, 1, accuracy: 0.001)
    }

    func testSlowTrendRaisesEtaGradually() {
        var e = ArrivalEstimator()
        e.update(remaining_s: 1000, at: 0)
        let s = drive(&e, from: 0, remaining: 1000, pace: 2, seconds: 120)  // half speed
        XCTAssertGreaterThan(e.factor, 1.4)
        XCTAssertGreaterThan(e.arrival!, 1000 + 30)
        XCTAssertLessThan(e.arrival!, s.t + s.remaining * 2)  // smoothing: not yet at the raw estimate
    }

    func testNeverJumpsMoreThanRate() {
        var e = ArrivalEstimator()
        e.update(remaining_s: 1000, at: 0)
        var prev = e.arrival!, worst = 0.0
        var r = 1000.0
        for t in 1...200 {  // a stop: no progress at all
            if t < 60 { r -= 1 }
            e.update(remaining_s: r, at: Double(t))
            worst = max(worst, abs(e.arrival! - prev)); prev = e.arrival!
        }
        XCTAssertLessThanOrEqual(worst, ArrivalEstimator.maxRate + 1e-9)
    }

    func testStoppedClockStillCountsDownBetweenFixes() {
        var e = ArrivalEstimator()
        e.update(remaining_s: 600, at: 100)
        XCTAssertEqual(e.remaining(at: 130), 570, accuracy: 0.01)
        XCTAssertEqual(e.remaining(at: 9999), 0)
    }

    func testResetAndRouteChangeIgnoreJump() {
        var e = ArrivalEstimator()
        e.update(remaining_s: 100, at: 0)
        e.update(remaining_s: 99, at: 1)
        e.update(remaining_s: 900, at: 2)  // reroute: remaining rises, the pair is not a sample
        XCTAssertEqual(e.factor, 1, accuracy: 0.05)
        e.reset()
        e.update(remaining_s: 900, at: 3)
        XCTAssertEqual(e.arrival!, 903, accuracy: 1e-9)
    }

    func testTrafficHookOffByDefaultAndAdds() {
        var e = ArrivalEstimator()
        XCTAssertNil(e.traffic)
        e.traffic = { _ in 120 }
        e.update(remaining_s: 600, at: 0)
        XCTAssertEqual(e.arrival!, 720, accuracy: 1e-9)
    }

    func testHorizonLimitsTheTrend() {
        var e = ArrivalEstimator()
        e.update(remaining_s: 36000, at: 0)
        _ = drive(&e, from: 0, remaining: 36000, pace: 2, seconds: 200)
        XCTAssertLessThan(e.arrival!, 36000 + 200 + 1000)  // at most (factor-1) * 900 s on top of the pace so far
    }
}

/// Replays GPX drives (Fixtures/*.gpx, made by app/scripts/make_eta_drives.py from the engine routes in Fixtures/*.route.json)
/// through RouteTracker and the estimator, and compares predicted with actual remaining time at 25, 50 and 75 % of the distance.
final class ArrivalReplayTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let drives = ["durham-raleigh", "chapelhill-greensboro", "raleigh-cary"]
    static let models = ["learned": "", "base": "base/"]  // fixture folders: routes with cost_model learned, and the default

    var worstStep = 0.0

    func replay(_ name: String, _ sub: String) throws -> [(pct: Int, actual: Double, smoothed: Double, static_: Double)] {
        let route = try JSONDecoder().decode(Route.self, from: Data(contentsOf: Self.dir.appendingPathComponent("\(sub)\(name).route.json")))
        let line = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        var tracker = RouteTracker(route: route, line: line)
        let gpx = try String(contentsOf: Self.dir.appendingPathComponent("\(sub)\(name).gpx"))
        let fixes = try NSRegularExpression(pattern: #"lat="([\d.-]+)" lon="([\d.-]+)""#).matches(in: gpx, range: NSRange(gpx.startIndex..., in: gpx))
            .map { m in (0...1).map { Double(gpx[Range(m.range(at: $0 + 1), in: gpx)!])! } }
        var e = ArrivalEstimator()
        var prev: Double?
        defer { print("\(name): largest arrival change in one update \(String(format: "%.2f", worstStep)) s") }
        var marks = [25, 50, 75], out: [(pct: Int, actual: Double, smoothed: Double, static_: Double)] = []
        var pending: [(pct: Int, smoothed: Double, static_: Double, t: Int)] = []
        for (t, f) in fixes.enumerated() {
            guard let p = tracker.update(GeoPoint(latitude: f[0], longitude: f[1])) else { continue }
            let r = e.update(remaining_s: p.remaining_s, at: Double(t))
            if let a = prev { worstStep = max(worstStep, abs(e.arrival! - a)) }
            prev = e.arrival
            if let m = marks.first, (1 - p.remaining_m / route.distance_m) * 100 >= Double(m) {
                pending.append((m, r, p.remaining_s, t)); marks.removeFirst()
            }
        }
        let end = fixes.count - 1
        for p in pending { out.append((p.pct, Double(end - p.t), p.smoothed, p.static_)) }
        return out
    }

    func testAccuracy() throws {
        for (model, sub) in Self.models.sorted(by: { $0.key < $1.key }) { try accuracy(model, sub) }
    }

    func accuracy(_ model: String, _ sub: String) throws {
        var table = "cost model: \(model)\n"
        table += "| drive | at | actual left | static ETA error | live ETA error |\n|---|---|---|---|---|\n"
        var worstLive = 0.0, sumLive = 0.0, sumStatic = 0.0, n = 0.0
        for name in Self.drives {
            for r in try replay(name, sub) {
                let (live, stat) = ((r.smoothed - r.actual) / r.actual * 100, (r.static_ - r.actual) / r.actual * 100)
                table += String(format: "| %@ | %d%% | %.0f s | %+.1f%% (%+.0f s) | %+.1f%% (%+.0f s) |\n", name, r.pct, r.actual, stat, r.static_ - r.actual, live, r.smoothed - r.actual)
                worstLive = max(worstLive, abs(live)); sumLive += abs(live); sumStatic += abs(stat); n += 1
            }
        }
        print(table + String(format: "\(model): mean |error|: static %.1f%%, live %.1f%%; worst live %.1f%%", sumStatic / n, sumLive / n, worstLive))
        XCTAssertLessThan(sumLive / n, sumStatic / n)
        XCTAssertLessThan(worstLive, 35)
        XCTAssertLessThanOrEqual(worstStep, ArrivalEstimator.maxRate + 1e-9)
    }
}
