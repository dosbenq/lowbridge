import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-069 evaluation: simulated drives up to the freeway exits and forks of the route fixtures (lane counts and target
/// lanes from LB-029 `lane_guidance`), with scripted true lanes, time-correlated GPS error and an imperfect lane-change
/// detector. Fixes are placed on the real route geometry and go back through `RouteTracker` and
/// `LaneEstimator.lateralOffset`, as the app would do. The simulator's error model is not the estimator's: the scenarios
/// sweep correlation time, bias size, detector recall and false alarms and wrong anchors around the estimator's defaults.
/// - `testFloor` always runs (small sample) and fails under the accuracy floors.
/// - The full table (results/m8/LB-069.md) is opt-in, in a release build:
///   LB_LANE_EVAL=300 swift test -c release --filter LaneEstimatorEvalTests   (from app/Guidance; writes data/lb069/)
final class LaneEstimatorEvalTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let repo = URL(fileURLWithPath: #filePath).appending(path: "../../../../../").standardized

    // MARK: Simulation model

    struct Scenario {
        var name: String
        var recall: Double, falseAlarmsPerKm: Double       // detector (LB-070)
        var biasSigma: Double, tau: Double, white: Double  // GPS lateral error, m and s
        var mapSigma: Double                               // OSM centerline offset, constant per drive
        var wrongAnchor: Double                            // chance the on-ramp anchor is wrong (car not in the right lane)
        var accuracy: Double                               // what the phone reports
    }

    static let scenarios = [
        Scenario(name: "Mounted phone, typical GPS", recall: 0.9, falseAlarmsPerKm: 0.1, biasSigma: 2.5, tau: 30, white: 1, mapSigma: 1, wrongAnchor: 0.05, accuracy: 5),
        Scenario(name: "Held phone (detector recall 0.6)", recall: 0.6, falseAlarmsPerKm: 0.3, biasSigma: 2.5, tau: 30, white: 1, mapSigma: 1, wrongAnchor: 0.05, accuracy: 5),
        Scenario(name: "Slow GPS error (tau 300 s, 3.5 m)", recall: 0.9, falseAlarmsPerKm: 0.1, biasSigma: 3.5, tau: 300, white: 1, mapSigma: 1.5, wrongAnchor: 0.05, accuracy: 5),
        Scenario(name: "Dual-frequency GPS (1.2 m)", recall: 0.9, falseAlarmsPerKm: 0.1, biasSigma: 1.2, tau: 30, white: 0.7, mapSigma: 0.7, wrongAnchor: 0.05, accuracy: 4),
        Scenario(name: "No detector (GPS and anchors only)", recall: 0, falseAlarmsPerKm: 0, biasSigma: 2.5, tau: 30, white: 1, mapSigma: 1, wrongAnchor: 0.05, accuracy: 5),
        Scenario(name: "Wrong anchors 25%", recall: 0.9, falseAlarmsPerKm: 0.1, biasSigma: 2.5, tau: 30, white: 1, mapSigma: 1, wrongAnchor: 0.25, accuracy: 5),
        Scenario(name: "Worst case (all of the above bad)", recall: 0.5, falseAlarmsPerKm: 0.5, biasSigma: 4, tau: 300, white: 1.5, mapSigma: 2, wrongAnchor: 0.2, accuracy: 8),
    ]

    /// A freeway lane moment: the exit or fork maneuver of a fixture route, its lanes, and how the approach starts.
    struct Moment {
        var name: String, route: String, maneuver: Int
        var anchored: Bool  // the approach starts at an on-ramp merge (right lane); otherwise the lane is unknown at the start
    }

    static let moments = [
        Moment(name: "NC-147 exit 1A (3 lanes)", route: "durham-raleigh", maneuver: 11, anchored: true),
        Moment(name: "I-885 exit 10 (4 lanes)", route: "durham-raleigh", maneuver: 13, anchored: true),
        Moment(name: "I-40/I-85 keep right onto I-40 (5 lanes)", route: "chapelhill-greensboro", maneuver: 8, anchored: false),
        Moment(name: "I-40 exit 227 (3 lanes)", route: "chapelhill-greensboro", maneuver: 9, anchored: false),
        Moment(name: "I-785 exit 18 (3 lanes)", route: "chapelhill-greensboro", maneuver: 11, anchored: true),
        Moment(name: "US-70 exit to Downtown (3 lanes)", route: "chapelhill-greensboro", maneuver: 14, anchored: false),
    ]

    struct RNG {  // SplitMix64, so runs repeat on every machine
        var s: UInt64
        mutating func next() -> Double {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        mutating func gauss() -> Double { (-2 * log(max(next(), 1e-300))).squareRoot() * cos(2 * .pi * next()) }
    }

    /// Per-fix outcome: the true lane, the estimate, and whether the fix is in the lane stage (the last 805 m).
    struct Sample { var truth: Int; var est: LaneEstimate; var stage: Bool; var offLine = false }  // offLine: the fix snapped > 30 m away

    struct Geometry {
        var route: Route, line: [GeoPoint], along: [Double]
        /// A tracker that has followed the route up to `s` (it searches only about 600 m ahead of its last snap).
        func tracker(upTo s: Double) -> RouteTracker {
            var t = RouteTracker(route: route, line: line), x = 0.0
            while x < s { _ = t.update(point(at: x, lateral: 0)); x += 100 }
            return t
        }
        func point(at s: Double, lateral: Double) -> GeoPoint {
            let i = min(max((along.firstIndex { $0 > s } ?? along.count - 1) - 1, 0), line.count - 2)
            let (a, b) = (line[i], line[i + 1]), seg = max(along[i + 1] - along[i], 1e-9), t = (s - along[i]) / seg
            let lat = a.latitude + t * (b.latitude - a.latitude), lon = a.longitude + t * (b.longitude - a.longitude)
            let br = RouteTracker.bearing(a, b) * .pi / 180, k = cos(lat * .pi / 180) * 111_195
            return GeoPoint(latitude: lat - lateral * sin(br) / 111_195, longitude: lon + lateral * cos(br) / k)
        }
    }

    static func geometry(_ name: String) throws -> Geometry {
        let route = try JSONDecoder().decode(Route.self, from: Data(contentsOf: fixtures.appendingPathComponent("\(name).route.json")))
        let line = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        var along = [0.0]
        for i in line.indices.dropFirst() { along.append(along[i - 1] + RouteTracker.meters(line[i - 1], line[i])) }
        return Geometry(route: route, line: line, along: along)
    }

    /// One simulated approach to moment `m`, 1 Hz fixes. Returns the samples.
    static func simulate(_ m: Moment, _ g: Geometry, _ sc: Scenario, _ rng: inout RNG, params: LaneEstimator.Params = .init(),
                         tracker warm: RouteTracker? = nil) -> [Sample] {
        let man = g.route.maneuvers[m.maneuver], lanes = man.lane_guidance!.lanes
        let n = lanes.count, valid = lanes.indices.filter { lanes[$0].valid }, w = 3.6
        let end = g.along[man.geometry_index], start = max(end - min(man.distance_before_m, 3000), 0), length = end - start
        // True lane plan: a start lane, random discretionary changes (0.4 per km), then the moves to the nearest valid lane,
        // started 1200 m before the exit (or at once on a short approach). A change takes 5 s.
        let lane = m.anchored ? (rng.next() < sc.wrongAnchor ? Int(rng.next() * Double(n - 1)) : n - 1) : Int(rng.next() * Double(n))
        var changes: [(s: Double, d: Int)] = []  // where each change starts, and its direction
        let mustMove = max(length - 1200, 0), speed = 25 + 7 * rng.next()
        var s = 0.0, cur = lane
        while true {
            s += -log(max(rng.next(), 1e-12)) / 0.4 * 1000
            guard s < mustMove else { break }
            let d = cur == 0 ? 1 : cur == n - 1 ? -1 : (rng.next() < 0.5 ? -1 : 1)
            changes.append((s, d)); cur += d; s += 8 * speed
        }
        s = max(mustMove, changes.last.map { $0.s + 8 * speed } ?? 0)
        while !valid.contains(cur) {
            let target = valid.min { abs($0 - cur) < abs($1 - cur) }!, d = target > cur ? 1 : -1
            changes.append((s, d)); cur += d; s += 8 * speed
        }
        // Detector reports: each real change with `recall`, 1 s after it ends; false alarms as a Poisson process.
        var reports: [(s: Double, d: Int)] = changes.compactMap { rng.next() < sc.recall ? ($0.s + 6 * speed, $0.d) : nil }
        if sc.falseAlarmsPerKm > 0 {
            var f = 0.0
            while true {
                f += -log(max(rng.next(), 1e-12)) / sc.falseAlarmsPerKm * 1000
                guard f < length else { break }
                reports.append((f, rng.next() < 0.5 ? -1 : 1))
            }
        }
        reports.sort { $0.s < $1.s }

        var est = LaneEstimator(laneCount: n, params: params)
        if m.anchored { est.anchor(lanes: [n - 1], laneCount: n) }
        var tracker = warm ?? g.tracker(upTo: start)
        let mapOffset = sc.mapSigma * rng.gauss()
        var bias = sc.biasSigma * rng.gauss(), out: [Sample] = [], r = 0, t = 0.0, offLine = 0
        let a = exp(-1 / sc.tau)
        while t * speed < length {
            let pos = t * speed
            // True lateral position: the lane centre, sliding over 5 s during a change; the true lane is the nearest one.
            var l = Double(lane)
            for c in changes where pos >= c.s { l += Double(c.d) * min((pos - c.s) / (5 * speed), 1) }
            let lat = (l - Double(n - 1) / 2) * w, truth = Int(l.rounded())
            // Estimator inputs for this second: lane-change reports, then time, then the fix.
            while r < reports.count && reports[r].s <= pos { est.laneChange(reports[r].d < 0 ? .left : .right); r += 1 }
            if t > 0 { est.advance(dt_s: 1, distance_m: speed) }
            bias = a * bias + sc.biasSigma * (1 - a * a).squareRoot() * rng.gauss()
            let fix = g.point(at: start + pos, lateral: lat + bias + mapOffset + sc.white * rng.gauss())
            // A fix the tracker snaps more than 30 m away is not on this road's cross-section (the app would skip it too).
            // It happens only in the last 30 m before the US-70 exit, where the tracker jumps ahead onto the ramp.
            if let p = tracker.update(fix), p.offset_m <= 30 || { offLine += 1; return false }() {
                est.gps(lateral_m: LaneEstimator.lateralOffset(fix: fix, snapped: p.snappedPoint, bearing: p.bearing), accuracy_m: sc.accuracy)
            }
            out.append(Sample(truth: truth, est: est.estimate, stage: length - pos <= 805, offLine: offLine > 0))
            offLine = 0
            t += 1
        }
        return out
    }

    // MARK: Metrics

    struct Stats {
        var offLine = 0
        var fixes = 0, shown = 0, right = 0, confSum = 0.0, brier = 0.0
        var stageFixes = 0, stageShown = 0, stageRight = 0, stageConf = 0.0
        var bins = [(n: Int, conf: Double, right: Int)](repeating: (0, 0, 0), count: 5)  // argmax confidence 0.5-0.6 ... 0.9-1.0
        var targetCalls = 0, targetRight = 0  // lane stage, shown: "you are in an exit lane" or not, right?
        mutating func add(_ s: Sample, valid: Set<Int>) {
            let pr = s.est.probabilities, top = pr.firstIndex(of: s.est.confidence)!
            fixes += 1; offLine += s.offLine ? 1 : 0
            brier += pr.indices.reduce(0) { $0 + pow($1 == s.truth ? 1 - pr[$1] : pr[$1], 2) }
            if s.est.confidence >= 0.5 {
                let b = min(Int((s.est.confidence - 0.5) * 10), 4)
                bins[b].n += 1; bins[b].conf += s.est.confidence; bins[b].right += top == s.truth ? 1 : 0
            }
            if let l = s.est.lane { shown += 1; right += l == s.truth ? 1 : 0; confSum += s.est.confidence }
            if s.stage {
                stageFixes += 1
                if let l = s.est.lane {
                    stageShown += 1; stageRight += l == s.truth ? 1 : 0; stageConf += s.est.confidence
                    targetCalls += 1; targetRight += valid.contains(l) == valid.contains(s.truth) ? 1 : 0
                }
            }
        }
        static func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.1f%%", 100 * Double(a) / Double(b)) }
        var ece: Double { bins.reduce(0) { $0 + abs($1.conf - Double($1.right)) } / Double(max(fixes, 1)) }
        var row: String {
            "\(Self.pct(stageShown, stageFixes)) | \(Self.pct(stageRight, stageShown)) | "
                + (stageShown > 0 ? String(format: "%.1f%%", 100 * stageConf / Double(stageShown)) : "-")
                + " | \(Self.pct(targetRight, targetCalls)) | \(Self.pct(shown, fixes)) | \(Self.pct(right, shown)) | "
                + String(format: "%.3f | %.3f", ece, brier / Double(max(fixes, 1)))
        }
    }

    /// Estimator parameters under test: the defaults, or LB_LANE_PARAMS=missed,precision,tau,sigma,anchor for a sweep.
    static var params: LaneEstimator.Params {
        var p = LaneEstimator.Params()
        if let v = ProcessInfo.processInfo.environment["LB_LANE_PARAMS"]?.split(separator: ",").map({ Double($0)! }) {
            (p.missedChangesPerKm, p.laneChangePrecision, p.biasTau_s, p.biasSigma_m, p.anchorReliability) = (v[0], v[1], v[2], v[3], v[4])
        }
        return p
    }

    static func run(_ sc: Scenario, drives: Int, seed: UInt64, only: [Int]? = nil) throws -> (all: Stats, each: [(String, Stats)]) {
        var all = Stats(), each: [(String, Stats)] = []
        for (mi, m) in moments.enumerated() where only?.contains(mi) ?? true {
            let g = try geometry(m.route)
            let valid = Set(g.route.maneuvers[m.maneuver].lane_guidance!.lanes.indices.filter { g.route.maneuvers[m.maneuver].lane_guidance!.lanes[$0].valid })
            var st = Stats(), rng = RNG(s: seed &+ UInt64(mi) &* 1_000_003)
            let man = g.route.maneuvers[m.maneuver], warm = g.tracker(upTo: max(g.along[man.geometry_index] - min(man.distance_before_m, 3000), 0))
            for _ in 0..<drives { for s in simulate(m, g, sc, &rng, params: params, tracker: warm) { st.add(s, valid: valid); all.add(s, valid: valid) } }
            each.append((m.name, st))
        }
        return (all, each)
    }

    static let header = "| Scenario | Lane stage: lane shown | correct when shown | mean confidence shown | exit-lane yes/no correct | Whole approach: shown | correct | ECE | Brier |\n|---|---|---|---|---|---|---|---|---|"

    // MARK: Tests

    /// Always on: a small sample of the two main scenarios, on the exits that start at an on-ramp, must clear the floors.
    func testFloor() throws {
        for (i, min) in [(0, (shown: 0.6, right: 0.88)), (1, (shown: 0.5, right: 0.83))] {
            let sc = Self.scenarios[i], st = try Self.run(sc, drives: 10, seed: 1, only: [0, 1, 4]).all
            print("| \(sc.name) | \(st.row) |")
            XCTAssertEqual(st.offLine, 0, "fixes snapped more than 30 m from the route: the tracker lost the route")
            XCTAssertGreaterThanOrEqual(Double(st.stageRight) / Double(max(st.stageShown, 1)), min.right, sc.name)
            XCTAssertGreaterThanOrEqual(Double(st.stageShown) / Double(max(st.stageFixes, 1)), min.shown, sc.name)
        }
    }

    /// Opt-in full evaluation: LB_LANE_EVAL=<drives per exit>.
    func testFullEvaluation() throws {
        guard let v = ProcessInfo.processInfo.environment["LB_LANE_EVAL"], let drives = Int(v) else { throw XCTSkip("set LB_LANE_EVAL") }
        var md = ["# LB-069 lane estimator evaluation (\(drives) simulated drives per exit, \(Self.moments.count) exits, seed 69)", "",
                  "## Scenarios", "", Self.header]
        var reliability: [String] = [], perMoment: [String] = [], offLine = 0, fixes = 0
        for (i, sc) in Self.scenarios.enumerated() {
            let (all, each) = try Self.run(sc, drives: drives, seed: 69)
            md.append("| \(sc.name) | \(all.row) |")
            XCTAssertLessThan(Double(all.offLine), 0.001 * Double(all.fixes), "\(sc.name): fixes snapped more than 30 m from the route")
            offLine += all.offLine; fixes += all.fixes
            if i == 0 || i == 1 {
                reliability.append("\n### Reliability: \(sc.name)\n\n| Confidence bin | Fixes | Mean confidence | Correct |\n|---|---|---|---|")
                for (b, x) in all.bins.enumerated() where x.n > 0 {
                    reliability.append(String(format: "| %.1f-%.1f | %d | %.3f | %.3f |", 0.5 + 0.1 * Double(b), 0.6 + 0.1 * Double(b), x.n, x.conf / Double(x.n), Double(x.right) / Double(x.n)))
                }
                perMoment.append("\n### Per exit: \(sc.name)\n\n" + Self.header.replacingOccurrences(of: "Scenario", with: "Exit"))
                for (name, st) in each { perMoment.append("| \(name) | \(st.row) |") }
            }
        }
        md += reliability + perMoment + ["", "Fixes skipped as more than 30 m from the route line: \(offLine) of \(fixes)."]
        let text = md.joined(separator: "\n") + "\n"
        print(text)
        let dir = Self.repo.appending(path: "data/lb069")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try text.write(to: dir.appending(path: "eval.md"), atomically: true, encoding: .utf8)
    }
}
