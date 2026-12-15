import Foundation
import XCTest
@testable import LowbridgeGuidance

/// LB-070: the lane-change detector on scripted synthetic drives.
final class LaneChangeDetectorTests: XCTestCase {
    typealias M = SyntheticMotion.Maneuver

    func detect(_ maneuvers: [M], speed: Double = 28, noise: SyntheticMotion.Noise = .none,
                mount: SIMD3<Double> = .zero, seed: UInt64 = 1) -> ([LaneChangeDetector.Event], SyntheticMotion.Trace, LaneChangeDetector) {
        let trace = SyntheticMotion.make(maneuvers, speed: speed, noise: noise, mount: mount, seed: seed)
        let (events, d) = LaneChangeEvaluation.run(trace)
        return (events, trace, d)
    }

    // MARK: Signs and frames

    func testVerticalYawRateSign() {
        // Phone flat, screen up: gravity is -z in the device frame; turning left (counter-clockwise from above) is +z.
        let flat = LaneChangeDetector.split(rotationRate: SIMD3(0, 0, 0.2), gravity: SIMD3(0, 0, -1))
        XCTAssertEqual(flat.yaw, 0.2, accuracy: 1e-9)
        XCTAssertEqual(flat.other, 0, accuracy: 1e-9)
        // Phone upright in a mount, screen facing the driver: gravity is -y; turning left is +y.
        let upright = LaneChangeDetector.split(rotationRate: SIMD3(0, 0.2, 0), gravity: SIMD3(0, -1, 0))
        XCTAssertEqual(upright.yaw, 0.2, accuracy: 1e-9)
        // Rotation about a horizontal axis is not yaw.
        let pitch = LaneChangeDetector.split(rotationRate: SIMD3(0.5, 0, 0), gravity: SIMD3(0, 0, -1))
        XCTAssertEqual(pitch.yaw, 0, accuracy: 1e-9)
        XCTAssertEqual(pitch.other, 0.5, accuracy: 1e-9)
    }

    func testProjectionRecoversYawForAnyMount() {
        for (k, mount) in [SIMD3<Double>(0, 0, 0), SIMD3(0.3, -1.2, 0.8), SIMD3(-0.5, -0.4, 2.5), SIMD3(1.2, 0.1, -2)].enumerated() {
            let trace = SyntheticMotion.make([.straight(seconds: 2), .curve(degrees: 30, radius: 300)], speed: 20, mount: mount, seed: UInt64(k))
            for (i, s) in trace.detectorSamples().enumerated() where i % 37 == 0 {
                XCTAssertEqual(s.yawRate, trace.trueYawRate[i], accuracy: 1e-9, "mount \(mount)")
            }
        }
    }

    func testGeneratorShiftIsOneLane() {
        // The path model, integrated independently: one lane change shifts the car 3.6 m and leaves the heading unchanged.
        let trace = SyntheticMotion.make([.laneChange(.left, seconds: 5)], speed: 30)
        var theta = 0.0, y = 0.0
        for w in trace.trueYawRate { theta += w / 50; y += 30 * sin(theta) / 50 }
        XCTAssertEqual(theta, 0, accuracy: 1e-3)
        XCTAssertEqual(y, 3.6, accuracy: 0.05)
    }

    // MARK: Scripted drives

    func testLeftAndRightOnFreeway() {
        let (events, trace, _) = detect([.straight(seconds: 10), .laneChange(.left, seconds: 5), .straight(seconds: 12),
                                         .laneChange(.right, seconds: 6), .straight(seconds: 8)])
        XCTAssertEqual(events.map(\.direction), [.left, .right])
        XCTAssertEqual(events.map(\.lanes), [1, 1])
        for (e, t) in zip(events, trace.truth) {
            XCTAssertEqual(e.start, t.start, accuracy: 1.0)
            XCTAssertEqual(e.end, t.end, accuracy: 1.5)
            XCTAssertEqual(abs(e.lateral), 3.6, accuracy: 0.6)
            XCTAssertLessThan(e.reportedAt - t.end, 2.5, "reported soon after the change ends")
            XCTAssertGreaterThan(e.confidence, 0.7)
        }
    }

    func testGentleFreewayChange() {
        // 8 s at 32 m/s (72 mph): the peak yaw rate is only about 0.6 deg/s.
        let (events, _, _) = detect([.straight(seconds: 10), .laneChange(.right, seconds: 8), .straight(seconds: 10)],
                                    speed: 32, noise: .mounted)
        XCTAssertEqual(events.map(\.direction), [.right])
    }

    func testCityChange() {
        let (events, _, _) = detect([.straight(seconds: 6), .laneChange(.left, seconds: 2.5), .straight(seconds: 6)],
                                    speed: 12, noise: .mounted)
        XCTAssertEqual(events.map(\.direction), [.left])
    }

    func testDoubleChangeCountsTwoLanes() {
        let (events, _, _) = detect([.straight(seconds: 10), .laneChange(.right, seconds: 9, lanes: 2), .straight(seconds: 10)],
                                    noise: .mounted)
        XCTAssertEqual(events.map(\.direction), [.right])
        XCTAssertEqual(events.first?.lanes, 2)
    }

    func testBackToBackChangesWithAPause() {
        let (events, _, _) = detect([.straight(seconds: 8), .laneChange(.left, seconds: 4), .straight(seconds: 3),
                                     .laneChange(.left, seconds: 4), .straight(seconds: 8)], noise: .mounted)
        XCTAssertEqual(events.map(\.direction), [.left, .left])
    }

    func testChangeInsideACurve() {
        let (events, _, _) = detect([.straight(seconds: 8), .curve(degrees: -50, radius: 700, laneChange: (.left, 5)),
                                     .straight(seconds: 8)], noise: .mounted)
        XCTAssertEqual(events.map(\.direction), [.left])
    }

    func testTiltedMountAndHandheldStillDetect() {
        let maneuvers: [M] = [.straight(seconds: 10), .laneChange(.left, seconds: 4), .straight(seconds: 10),
                              .laneChange(.right, seconds: 4), .straight(seconds: 10)]
        let (mounted, _, _) = detect(maneuvers, noise: .mounted, mount: SIMD3(0.4, -1.1, 2.0), seed: 5)
        XCTAssertEqual(mounted.map(\.direction), [.left, .right])
        var handheld = SyntheticMotion.Noise.handheld
        handheld.handlingPerMinute = 0  // handling is scored in the eval; here only the wobble
        let (held, _, _) = detect(maneuvers, noise: handheld, mount: SIMD3(0.2, -0.7, 0.3), seed: 6)
        XCTAssertEqual(held.map(\.direction), [.left, .right])
    }

    // MARK: Not lane changes

    func testSteadyCurveIsNotALaneChange() {
        let (events, _, _) = detect([.straight(seconds: 8), .curve(degrees: 45, radius: 500), .straight(seconds: 8),
                                     .curve(degrees: -30, radius: 900), .straight(seconds: 8)], noise: .mounted)
        XCTAssertEqual(events, [])
    }

    func testRoadSBendIsNotALaneChange() {
        let (events, _, _) = detect([.straight(seconds: 8), .sBend(offset: 25, length: 400), .straight(seconds: 8),
                                     .sBend(offset: -15, length: 250), .straight(seconds: 8)], noise: .mounted)
        XCTAssertEqual(events, [])
    }

    func testJunctionTurnIsNotALaneChange() {
        let (events, _, d) = detect([.straight(seconds: 8), .turn(degrees: -90, seconds: 5, speed: 7), .straight(seconds: 8),
                                     .turn(degrees: 90, seconds: 6, speed: 6), .straight(seconds: 8)], speed: 14, noise: .mounted)
        XCTAssertEqual(events, [])
        XCTAssertGreaterThan(d.rejected[.turn, default: 0] + d.rejected[.slow, default: 0], 0)
    }

    func testNoiseBiasAndSpeedChangesAlone() {
        var noise = SyntheticMotion.Noise.loose
        noise.bias = 0.01  // ten times the mounted bias
        noise.handlingPerMinute = 0
        let (events, _, _) = detect([.straight(seconds: 60), .speed(to: 20, seconds: 10), .straight(seconds: 60),
                                     .speed(to: 30, seconds: 10), .straight(seconds: 60)], noise: noise, mount: SIMD3(0.3, -0.9, 1), seed: 9)
        XCTAssertEqual(events, [])
    }

    func testHandlingThePhoneIsIgnored() {
        // A 1.5 rad/s pick-up in the middle of a straight: rejected as handling, never a lane change.
        var noise = SyntheticMotion.Noise.mounted
        noise.handlingPerMinute = 6
        let (events, _, d) = detect([.straight(seconds: 120)], noise: noise, seed: 11)
        XCTAssertEqual(events, [])
        _ = d
    }

    func testSlowTrafficIsIgnored() {
        let (events, _, _) = detect([.straight(seconds: 5), .laneChange(.left, seconds: 3), .straight(seconds: 5)], speed: 4)
        XCTAssertEqual(events, [])
    }

    // MARK: Into the lane estimator (LB-069)

    func testEventsMoveTheLaneEstimate() {
        // After a right turn onto a 3-lane road the car is in the right lane; two left changes put it in the left lane.
        var estimator = LaneEstimator(laneCount: 3)
        estimator.anchor(lanes: [2], laneCount: 3)
        let (events, _, _) = detect([.straight(seconds: 10), .laneChange(.left, seconds: 5), .straight(seconds: 8),
                                     .laneChange(.left, seconds: 5), .straight(seconds: 10)], noise: .mounted, seed: 3)
        XCTAssertEqual(events.count, 2)
        for e in events {
            for _ in 0..<e.lanes { estimator.laneChange(e.direction == .left ? .left : .right, precision: e.confidence) }
        }
        let p = estimator.marginal
        XCTAssertEqual(p.firstIndex(of: p.max()!), 0)
        XCTAssertGreaterThan(p[0], 0.5)
    }

    // MARK: Accuracy on random drives (the numbers are in results/m8/LB-070.md)

    func testSyntheticAccuracy() {
        let rows = LaneChangeEvaluation.synthetic(drives: 2, minutes: 6)
        func row(_ road: LaneChangeEvaluation.Road, _ noise: String, negatives: Bool = false) -> LaneChangeEvaluation.Score {
            rows.first { $0.road == road && $0.noise == noise && $0.negativesOnly == negatives }!.score
        }
        for r in rows {
            print(String(format: "LB-070 accuracy %@ %@ %@: %d/%d recall %.2f precision %.2f, %.1f false alarms/h", r.road.rawValue, r.noise,
                         r.negativesOnly ? "negatives" : "mixed", r.score.hits, r.score.truths, r.score.recall, r.score.precision,
                         r.score.falseAlarmsPerHour))
        }
        for road in LaneChangeEvaluation.Road.allCases {
            for noise in ["ideal", "mounted"] {
                let s = row(road, noise)
                XCTAssertGreaterThan(s.truths, 10)
                XCTAssertGreaterThanOrEqual(s.recall, 0.85, "\(road) \(noise)")  // 93 to 98% over 20 drives
                XCTAssertGreaterThanOrEqual(s.precision, 0.9, "\(road) \(noise)")
                XCTAssertEqual(s.wrongDirection, 0, "\(road) \(noise)")
                XCTAssertLessThanOrEqual(row(road, noise, negatives: true).falseAlarmsPerHour, 6, "\(road) \(noise)")
            }
            // A held phone misses about half (52 to 64% over 20 drives); what it reports must still be right.
            XCTAssertGreaterThanOrEqual(row(road, "handheld").recall, 0.35, "\(road) handheld")
            XCTAssertGreaterThanOrEqual(row(road, "handheld").precision, 0.85, "\(road) handheld")
        }
    }
}
