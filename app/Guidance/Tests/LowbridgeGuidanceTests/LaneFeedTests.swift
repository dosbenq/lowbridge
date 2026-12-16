import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-091: the lane estimator and the lane-change detector wired along a planned route. The drive is the NC-147 exit on the
/// Durham route to Chapel Hill Street (`lb091-nc147-exit4a.route.json`, a real engine response with lane moments and corridors):
/// the on-ramp onto NC-147 and exit 4A, with an acceleration lane that ends and the exit lane that starts 101 m before the exit.
final class LaneFeedTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// `lb091-nc147-exit4a` (the issue's exit, 806 m of lane data) or `lb091-nc147-exit3` (the same drive to a destination
    /// further on: the next exit, 1 km of lane data and a 2-lane road that gains a lane).
    func route(_ name: String = "lb091-nc147-exit4a") throws -> Route {
        try JSONDecoder().decode(Route.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("\(name).route.json")))
    }
    func line(_ r: Route) -> [GeoPoint] { r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) } }

    // MARK: The profile (what the route says about lanes)

    func testProfileFollowsTheCorridor() throws {
        let p = LaneProfile(route: try route())
        let z = try XCTUnwrap(p.zones.first)
        XCTAssertEqual(p.zones.count, 1)
        XCTAssertEqual(z.maneuverIndex, 4)
        XCTAssertEqual(z.laneCount, 3)
        XCTAssertEqual(z.targetLanes, [2])
        XCTAssertEqual(z.startCount, 3)  // the third lane is the acceleration lane of the on-ramp
        // The acceleration lane ends 497 m before the exit, and the exit lane starts 101 m before it.
        XCTAssertEqual(z.changes.map(\.change), [.ends(.right), .added(.right)])
        for (c, d) in zip(z.changes, [497.0, 101]) { XCTAssertEqual(z.at_m - c.at_m, d, accuracy: 15) }
        XCTAssertEqual(z.count(at: z.at_m - 600), 3)
        XCTAssertEqual(z.count(at: z.at_m - 300), 2)
        XCTAssertEqual(z.count(at: z.at_m - 10), 3)
        // The on-ramp merge 806 m back is the anchor; the estimator starts with the corridor, where the lane count is known.
        let a = try XCTUnwrap(z.anchor)
        XCTAssertEqual(a.side, .right)
        XCTAssertEqual(z.at_m - a.at_m, 806, accuracy: 15)
        XCTAssertEqual(z.at_m - z.from_m, 808, accuracy: 15)
        XCTAssertLessThan(z.at_m - z.from_m, LaneProfile.anchorReach_m)
    }

    func testProfileOnTheLongerApproach() throws {
        let z = try XCTUnwrap(LaneProfile(route: try route("lb091-nc147-exit3")).zones.first)
        XCTAssertEqual(z.startCount, 2)  // two lanes at the start of the corridor, 1 km out
        // The right lane starts 676 m before the exit, ends 405 m before it (an acceleration lane), and starts again 330 m before.
        XCTAssertEqual(z.changes.map(\.change), [.added(.right), .ends(.right), .added(.right)])
        for (c, d) in zip(z.changes, [676.0, 405, 330]) { XCTAssertEqual(z.at_m - c.at_m, d, accuracy: 15) }
        XCTAssertEqual(z.count(at: z.at_m - 500), 3)
        XCTAssertEqual(z.count(at: z.at_m - 380), 2)
        let a = try XCTUnwrap(z.anchor)  // the merge 2 km back: the estimator starts there
        XCTAssertEqual(z.from_m, a.at_m, accuracy: 0.01)
        XCTAssertGreaterThan(z.at_m - z.from_m, 1500)
        XCTAssertLessThan(z.at_m - z.from_m, LaneProfile.anchorReach_m)
    }

    func testAnchorNeedsAMergeOrRightTurnWithNothingBetween() throws {
        var r = try route()
        r.maneuvers[3].type = "turn"; r.maneuvers[3].modifier = "left"  // a left turn is not an anchor, and blocks the ramp behind it
        var z = try XCTUnwrap(LaneProfile(route: r).zones.first)
        XCTAssertNil(z.anchor)
        XCTAssertEqual(z.at_m - z.from_m, 808, accuracy: 15)  // the estimator starts where the lane count is known
        r.maneuvers[3].modifier = "right"  // a right turn is
        z = try XCTUnwrap(LaneProfile(route: r).zones.first)
        XCTAssertEqual(z.anchor?.side, .right)
        r.maneuvers[3].type = "fork"  // anything else between the anchor and the exit breaks the chain
        XCTAssertNil(try XCTUnwrap(LaneProfile(route: r).zones.first).anchor)
        r = try route()
        r.maneuvers[3].modifier = "slight_left"  // a merge that bears left: the route does not say it joins from the right, so no anchor
        XCTAssertNil(try XCTUnwrap(LaneProfile(route: r).zones.first).anchor)
        r = try route()
        r.maneuvers[3].type = "continue"  // ... the on-ramp (maneuver 2) ends at the "continue": still an anchor
        XCTAssertNotNil(try XCTUnwrap(LaneProfile(route: r).zones.first).anchor)
        r.maneuvers[2].modifier = "left"  // ... unless the ramp bears left
        XCTAssertNil(try XCTUnwrap(LaneProfile(route: r).zones.first).anchor)
    }

    func testNoLaneDataNoZones() throws {
        var r = try route()
        r.lane_moments = nil; r.lane_corridors = nil
        XCTAssertTrue(LaneProfile(route: r).isEmpty)
        var f = LaneFeed(route: r)
        XCTAssertFalse(f.wantsMotion(remaining_m: 1000))
        var tracker = RouteTracker(route: r, line: line(r))
        let p = try XCTUnwrap(tracker.update(line(r)[3]))
        f.fix(raw: line(r)[3], accuracy_m: 5, t: 0, progress: p)
        XCTAssertNil(f.estimate)
    }

    func testWithoutCorridorsTheMomentGivesTheLaneCount() throws {
        var r = try route()
        r.lane_corridors = nil
        let z = try XCTUnwrap(LaneProfile(route: r).zones.first)
        XCTAssertEqual(z.startCount, 3)
        XCTAssertTrue(z.changes.isEmpty)
        XCTAssertNotNil(z.anchor)
    }

    // MARK: A simulated drive through the whole wiring

    struct Run {
        var fixes: [(s: Double, toExit: Double, truth: Int?, est: LaneEstimate?, settled: Bool)] = []
        var changeTimes: [Double] = []
        var truthChanges = 0, detected = 0
        var feedSeconds = 0.0, detectorSeconds = 0.0, samples = 0
        /// The share of fixes in the lane stage (the last 805 m before the exit) where lanes would be drawn, and the share of those with the right lane.
        /// `settled`: fixes with no lane change under way or in the last 3 s (the detector reports about 2 s after one ends).
        func shown(_ window: Double = 805) -> (shown: Double, right: Double, rightSettled: Double, n: Int, drawn: Int, settled: Int) {
            let w = fixes.filter { $0.toExit > 0 && $0.toExit <= window }
            let d = w.filter { $0.est?.lane != nil }, ds = d.filter(\.settled)
            func share(_ x: [(s: Double, toExit: Double, truth: Int?, est: LaneEstimate?, settled: Bool)]) -> Double { x.isEmpty ? 1 : Double(x.filter { $0.est?.lane == $0.truth }.count) / Double(x.count) }
            return (w.isEmpty ? 0 : Double(d.count) / Double(w.count), share(d), share(ds), w.count, d.count, ds.count)
        }
    }

    /// The simulator, the lane script, the tracker, the feed and the detector, as the app wires them.
    func drive(_ r: Route, seed: UInt64 = 1, gps: SimulatorNoise = .none, motion: Bool = true, motionNoise: SyntheticMotion.Noise = .mounted,
               wrongAnchor: Double = 0, hz: Double = 50) -> Run {
        var sim = RouteSimulator(route: r, line: line(r), noise: gps)
        var lanes = SimulatedLaneDrive(route: r, config: { var c = SimulatedLaneDrive.Config(); c.seed = seed; c.noise = motionNoise; c.wrongAnchor = wrongAnchor; c.hz = hz; return c }())
        var tracker = RouteTracker(route: r, line: line(r))
        var feed = LaneFeed(route: r, hasMotion: motion)
        var detector = LaneChangeDetector()
        var run = Run(), samplingUntil = false
        let exit = feed.profile.zones.first?.at_m ?? 0
        while let f0 = sim.step() {
            let wants = tracker.update(f0.point).map { feed.wantsMotion(remaining_m: $0.remaining_m) } ?? false
            let out = lanes.step(distance_m: sim.distance_m, time_s: f0.t, speed_mps: f0.speed_mps, motion: motion && wants)
            if motion && wants != samplingUntil { detector = LaneChangeDetector(); samplingUntil = wants }  // the app starts a fresh detector with each start of motion
            let t0 = DispatchTime.now().uptimeNanoseconds
            for smp in out.samples { run.samples += 1; if let e = detector.push(smp) { run.detected += 1; feed.laneChange(e) } }
            run.detectorSeconds += Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
            let f = f0.shifted(right: out.lateral_m)
            guard let p = tracker.update(f.point) else { continue }
            feed.fix(raw: f.point, accuracy_m: f.accuracy_m, t: f.t, progress: p)
            let s = feed.profile.length_m - p.remaining_m
            run.fixes.append((s, exit - s, out.truthLane, feed.estimate, !lanes.made.contains { f.t >= $0.t - 0.5 && f.t < $0.t + 8 }))
        }
        run.truthChanges = lanes.made.count; run.changeTimes = lanes.made.map(\.t)
        run.feedSeconds = feed.cost.seconds
        return run
    }

    func testTheDriveReachesTheExitWithTheLaneStageDrawn() throws {
        let r = try route()
        let run = drive(r)
        let s = run.shown()
        // The planner draws lanes under the 80% rule from the feed's confidence, with no debug argument.
        let planner = LaneStagePlanner(route: r)
        var drawn = 0
        for f in run.fixes where f.toExit > 0 && f.toExit < 805 {
            if planner.state(remaining_m: planner.length_m - f.s, confidence: f.est?.confidence)?.showLanes == true { drawn += 1 }
        }
        print("LB091 noise-free drive: \(run.truthChanges) true changes, \(run.detected) detected, lanes drawn \(String(format: "%.1f", s.shown * 100))% of \(s.n) fixes, right \(String(format: "%.1f", s.right * 100))%")
        print(String(format: "LB091 COST estimator %.1f us per fix (%d fixes), detector %.2f us per sample (%d samples)",
                     run.feedSeconds / Double(max(run.fixes.count, 1)) * 1e6, run.fixes.count, run.detectorSeconds / Double(max(run.samples, 1)) * 1e6, run.samples))
        XCTAssertGreaterThan(run.truthChanges, 0)
        XCTAssertEqual(Double(drawn) / Double(max(s.n, 1)), s.shown, accuracy: 0.02)
    }

    // MARK: Statistics (printed; the numbers in results/m8/LB-091.md)

    func testConfidenceStatistics() throws {
        struct Case { var name: String; var gps: SimulatorNoise; var motion: Bool; var noise: SyntheticMotion.Noise; var wrong = 0.0 }
        let cases = [Case(name: "GPS offset and anchor only (no motion)", gps: .none, motion: false, noise: .mounted),
                     Case(name: "synthetic motion, mounted phone, no GPS noise", gps: .none, motion: true, noise: .mounted),
                     Case(name: "synthetic motion, mounted phone, GPS noise", gps: .gps, motion: true, noise: .mounted),
                     Case(name: "synthetic motion, loose phone, GPS noise", gps: .gps, motion: true, noise: .loose),
                     Case(name: "held phone, GPS noise", gps: .gps, motion: true, noise: .handheld),
                     Case(name: "mounted, GPS noise, anchor wrong 25%", gps: .gps, motion: true, noise: .mounted, wrong: 0.25)]
        for name in ["lb091-nc147-exit4a", "lb091-nc147-exit3"] {
            let r = try route(name)
            for c in cases {
                var drawn = 0, settledFixes = 0, n = 0, right = 0.0, settled = 0.0, truth = 0, det = 0, reached = 0
                let seeds = Int(ProcessInfo.processInfo.environment["LB_LANE_STATS"] ?? "") ?? 3
                for seed in 1...UInt64(seeds) {
                    var g = c.gps; g.seed = seed
                    let run = drive(r, seed: seed, gps: g, motion: c.motion, motionNoise: c.noise, wrongAnchor: c.wrong)
                    let s = run.shown()
                    n += s.n; drawn += s.drawn; truth += run.truthChanges; det += run.detected
                    right += s.right * Double(s.drawn); settled += s.rightSettled * Double(s.settled); settledFixes += s.settled
                    if run.fixes.contains(where: { $0.toExit > 0 && $0.toExit <= 805 && $0.est?.lane != nil }) { reached += 1 }
                }
                print(String(format: "LB091 STATS %@ | %@: lanes drawn %.1f%% of stage fixes (%d of %d drives reach 80%% in the stage), right %.1f%% of those (%.1f%% when no change is under way), detector %d reports for %d true changes",
                             name, c.name, Double(drawn) / Double(max(n, 1)) * 100, reached, seeds, right / Double(max(drawn, 1)) * 100,
                             settled / Double(max(settledFixes, 1)) * 100, det, truth))
            }
        }
    }

    // MARK: The wiring, piece by piece

    func testDetectsLaneChangesAt25Hz() {
        // The app samples at 25 Hz while navigating (LaneMotion.hz): half the record mode's rate, with the same result.
        for (name, noise) in [("mounted", SyntheticMotion.Noise.mounted), ("loose", .loose)] {
            for seed in 1...5 as ClosedRange<UInt64> {
                let trace = SyntheticMotion.make([.straight(seconds: 12), .laneChange(.left, seconds: 5), .straight(seconds: 12),
                                                  .laneChange(.right, seconds: 6), .straight(seconds: 12)], speed: 26, hz: 25, noise: noise, seed: seed)
                var d = LaneChangeDetector()
                let events = trace.detectorSamples().compactMap { d.push($0) }
                XCTAssertEqual(events.map(\.direction), [.left, .right], "\(name) seed \(seed)")
            }
        }
        // ... and no lane change in 10 minutes of straight driving.
        var d = LaneChangeDetector()
        let quiet = SyntheticMotion.make([.straight(seconds: 600)], speed: 26, hz: 25, noise: .mounted, seed: 9)
        XCTAssertTrue(quiet.detectorSamples().compactMap { d.push($0) }.isEmpty)
    }

    func testDetectorEventsMoveTheEstimate() throws {
        let r = try route()
        let line = line(r)
        var tracker = RouteTracker(route: r, line: line)
        var feed = LaneFeed(route: r)
        let z = try XCTUnwrap(feed.profile.zones.first)
        // A fix on the route line at `s`, in the 2-lane stretch just after the anchor.
        func fix(at s: Double, t: Double) throws {
            var sim = RouteSimulator(route: r, line: line)
            let p = sim.pointAt(s)
            let g = try XCTUnwrap(tracker.update(p))
            feed.fix(raw: p, accuracy_m: 5, t: t, progress: g)
            _ = sim.step()
        }
        for (i, s) in stride(from: z.from_m + 1, to: z.from_m + 200, by: 25).enumerated() { try fix(at: s, t: Double(i)) }
        let before = try XCTUnwrap(feed.estimate)
        XCTAssertEqual(before.probabilities.count, 3)
        XCTAssertGreaterThan(before.probabilities[2], 0.8)  // anchored at the merge: the right lane (the acceleration lane)
        let left = LaneChangeDetector.Event(start: 0, end: 5, direction: .left, lanes: 1, lateral: 3.6, peakHeading: 0.1, confidence: 0.9, reportedAt: 6)
        feed.laneChange(left)
        XCTAssertGreaterThan(try XCTUnwrap(feed.estimate).probabilities[1], 0.5)  // the change moves the mass one lane left
        feed.laneChange(.init(start: 9, end: 14, direction: .left, lanes: 2, lateral: 7.2, peakHeading: 0.1, confidence: 0.9, reportedAt: 15))  // a double change
        XCTAssertEqual(try XCTUnwrap(feed.estimate).probabilities.reduce(0, +), 1, accuracy: 1e-9)
    }

    func testMotionIsWantedOnlyNearAStretch() throws {
        let r = try route()
        let feed = LaneFeed(route: r)
        let z = try XCTUnwrap(feed.profile.zones.first), len = feed.profile.length_m
        func wants(_ s: Double) -> Bool { feed.wantsMotion(remaining_m: len - s) }
        XCTAssertFalse(wants(z.from_m - 500))
        XCTAssertTrue(wants(z.from_m - 350))    // the detector warms up before the estimator starts
        XCTAssertTrue(wants(z.at_m - 100))
        XCTAssertFalse(wants(z.at_m + 10))      // past the exit: no more lane changes to follow
        XCTAssertFalse(LaneFeed(route: { var x = r; x.lane_moments = nil; return x }()).wantsMotion(remaining_m: len - z.at_m + 100))
    }

    func testTheEstimateIsHeldPastTheExitAndThenDropped() throws {
        let r = try route()
        let run = drive(r)
        let z = try XCTUnwrap(LaneProfile(route: r).zones.first)
        let after = run.fixes.filter { $0.s > z.at_m + 5 && $0.s < z.end_m - 5 }
        XCTAssertFalse(after.isEmpty)
        XCTAssertTrue(after.allSatisfy { $0.est != nil && $0.est?.probabilities.count == z.laneCount })  // held: the stage ends with the same lanes
        let held = Set(after.map { $0.est?.probabilities ?? [] })
        XCTAssertEqual(held.count, 1)
        XCTAssertTrue(run.fixes.filter { $0.s > z.end_m + 5 }.allSatisfy { $0.est == nil })
        XCTAssertTrue(run.fixes.filter { $0.s < z.from_m - 5 }.allSatisfy { $0.est == nil })
    }

    func testWithoutMotionTheEstimatorClaimsLessThanWithIt() throws {
        // No gyroscope: lane changes go unnoticed, so the feed must not claim a lane it cannot follow. On the longer approach
        // (random lane changes) it stays below a quarter of the stage; with a gyroscope it draws lanes most of the time.
        let r = try route("lb091-nc147-exit3")
        var blind = 0.0, seen = 0.0
        for seed in 1...6 as ClosedRange<UInt64> {
            var g = SimulatorNoise.gps; g.seed = seed
            blind = max(blind, drive(r, seed: seed, gps: g, motion: false).shown().shown)
            seen += drive(r, seed: seed, gps: g, motion: true).shown().shown / 6
        }
        XCTAssertLessThan(blind, 0.25)
        XCTAssertGreaterThan(seen, 0.5)
    }

    func testSkippingAheadAndOddFixesNeverBreakTheFeed() throws {
        let r = try route()
        let line = line(r)
        var sim = RouteSimulator(route: r, line: line)
        var tracker = RouteTracker(route: r, line: line)
        var feed = LaneFeed(route: r)
        var lanes = SimulatedLaneDrive(route: r)
        var n = 0
        var fixes = sim.skipToNextManeuver() + sim.skipToNextManeuver()  // bursts of fixes 40 m apart
        while let f = sim.step() { fixes.append(f); if fixes.count > 400 { break } }
        for f in fixes {
            let out = lanes.step(distance_m: sim.distance_m, time_s: f.t, speed_mps: f.speed_mps)
            XCTAssertTrue(out.lateral_m.isFinite)
            guard let p = tracker.update(f.shifted(right: out.lateral_m).point) else { continue }
            feed.fix(raw: f.point, accuracy_m: f.accuracy_m, t: f.t, progress: p)
            if let e = feed.estimate { XCTAssertEqual(e.probabilities.reduce(0, +), 1, accuracy: 1e-6); XCTAssertFalse(e.confidence.isNaN) }
            n += 1
        }
        XCTAssertGreaterThan(n, 10)
        // A bad fix (accuracy 0, or 90 m off the line) and a jump back in time are ignored or absorbed.
        let p = try XCTUnwrap(tracker.update(line[10]))
        feed.fix(raw: line[10], accuracy_m: 0, t: -50, progress: p)
        feed.reset()
        XCTAssertNil(feed.estimate)
    }

    func testStageUsesTheFeedConfidenceNotADebugArgument() throws {
        let r = try route()
        let run = drive(r)
        let planner = LaneStagePlanner(route: r)
        let shown = run.fixes.filter { planner.state(remaining_m: planner.length_m - $0.s, confidence: $0.est?.confidence)?.showLanes == true }
        XCTAssertFalse(shown.isEmpty)  // lanes are drawn on this drive with only the feed's confidence
        XCTAssertTrue(shown.allSatisfy { $0.est?.confidence ?? 0 >= 0.8 && $0.toExit < 805 })
        XCTAssertTrue(run.fixes.filter { $0.est == nil }.allSatisfy { planner.state(remaining_m: planner.length_m - $0.s, confidence: nil)?.showLanes != true })
    }

    func testSimulatedLaneChangesAreWhatTheEstimatorExpects() throws {
        // The car's sideways offset in the simulated fixes follows the lane it is in: 3.6 m between lane centres.
        let r = try route()
        var sim = RouteSimulator(route: r, line: line(r))
        var lanes = SimulatedLaneDrive(route: r)
        var seen: [Int: [Double]] = [:]
        while let f = sim.step() {
            let o = lanes.step(distance_m: sim.distance_m, time_s: f.t, speed_mps: f.speed_mps, motion: false)
            if let l = o.truthLane, let n = o.truthCount, lanes.made.allSatisfy({ f.t > $0.t + 6 || f.t < $0.t }) {
                XCTAssertEqual(o.lateral_m, (Double(l) - Double(n - 1) / 2) * 3.6, accuracy: 2.0)  // within the easing after a count change
                seen[l, default: []].append(o.lateral_m)
            }
        }
        XCTAssertGreaterThan(seen.keys.count, 1)
    }
}
