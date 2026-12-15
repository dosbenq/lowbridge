import XCTest
@testable import LowbridgeGuidance

/// LB-069 synthetic drives: a right-turn anchor, two lane changes, a lane drop, and the 80% display rule.
final class LaneEstimatorTests: XCTestCase {
    let w = 3.6

    /// Drive `seconds` at 1 Hz and 29 m/s with GPS fixes `lateral` m right of the centerline (accuracy 5 m).
    func drive(_ e: inout LaneEstimator, seconds: Int, lateral: Double?) {
        for _ in 0..<seconds {
            e.advance(dt_s: 1, distance_m: 29)
            if let l = lateral { e.gps(lateral_m: l, accuracy_m: 5) }
        }
    }

    func center(_ lane: Int, of n: Int) -> Double { (Double(lane) - Double(n - 1) / 2) * w }

    func testStartsUnknown() {
        let e = LaneEstimator(laneCount: 3)
        XCTAssertNil(e.estimate.lane)
        XCTAssertEqual(e.estimate.probabilities.reduce(0, +), 1, accuracy: 1e-9)
    }

    func testRightTurnAnchor() {
        var e = LaneEstimator(laneCount: 2)
        e.anchor(lanes: [2], laneCount: 3)  // turned right onto a 3-lane road
        XCTAssertEqual(e.estimate.lane, 2)
        XCTAssertGreaterThanOrEqual(e.estimate.confidence, 0.9)
        drive(&e, seconds: 20, lateral: center(2, of: 3))  // GPS agrees: still shown
        XCTAssertEqual(e.estimate.lane, 2)
    }

    func testTwoLaneChanges() {
        var e = LaneEstimator(laneCount: 4)
        e.anchor(lanes: [3], laneCount: 4)  // merged from an on-ramp on the right
        drive(&e, seconds: 10, lateral: center(3, of: 4))
        e.laneChange(.left)
        drive(&e, seconds: 10, lateral: center(2, of: 4))
        e.laneChange(.left)
        // Right after two changes the estimate is not sure enough: no lanes drawn.
        XCTAssertNil(e.estimate.lane)
        XCTAssertEqual(e.marginal.firstIndex(of: e.marginal.max()!), 1)
        // GPS that keeps agreeing with lane 1 brings it back.
        drive(&e, seconds: 20, lateral: center(1, of: 4))
        XCTAssertEqual(e.estimate.lane, 1)
    }

    func testTwoLaneChangesWithoutGPSStayUnknown() {
        var e = LaneEstimator(laneCount: 4)
        e.anchor(lanes: [3], laneCount: 4)
        e.laneChange(.left); e.laneChange(.left)
        XCTAssertNil(e.estimate.lane)
        XCTAssertEqual(e.marginal.firstIndex(of: e.marginal.max()!), 1)
    }

    func testLaneDrop() {
        var e = LaneEstimator(laneCount: 3)
        e.anchor(lanes: [2], laneCount: 3)
        drive(&e, seconds: 10, lateral: center(2, of: 3))
        e.laneEnds(on: .right)  // the right lane merges left: the car is now in the right lane of 2
        XCTAssertEqual(e.laneCount, 2)
        XCTAssertEqual(e.estimate.lane, 1)
        drive(&e, seconds: 10, lateral: center(1, of: 2))
        XCTAssertEqual(e.estimate.lane, 1)
    }

    func testExitOnlyLaneLeavesWhileCarStays() {
        var e = LaneEstimator(laneCount: 3)
        e.anchor(lanes: [1, 2], laneCount: 3)  // middle or right
        e.laneLeaves(on: .right)               // the right lane left as an exit and we stayed on: middle, now the right of 2
        XCTAssertEqual(e.estimate.lane, 1)
    }

    func testTakingAnExitKeepsItsLanes() {
        var e = LaneEstimator(laneCount: 4)
        e.anchor(lanes: [2, 3], laneCount: 4)
        e.keepOnly(lanes: [2, 3])  // a two-lane exit fed by lanes 2 and 3
        XCTAssertEqual(e.laneCount, 2)
        XCTAssertEqual(e.estimate.probabilities.reduce(0, +), 1, accuracy: 1e-9)
    }

    func testLaneAddedOnLeftShiftsIndices() {
        var e = LaneEstimator(laneCount: 2)
        e.anchor(lanes: [0], laneCount: 2)
        e.laneAdded(on: .left)
        XCTAssertEqual(e.estimate.lane, 1)
        XCTAssertEqual(e.marginal[0], 0, accuracy: 1e-12)
    }

    /// GPS alone (about one lane of error) must never claim a lane on a 4-lane freeway.
    func testGPSAloneNeverReachesTheThreshold() {
        var e = LaneEstimator(laneCount: 4)
        for t in 0..<300 {
            e.advance(dt_s: 1, distance_m: 29)
            e.gps(lateral_m: center(1, of: 4) + sin(Double(t) / 7), accuracy_m: 5)
            XCTAssertNil(e.estimate.lane, "second \(t): \(e.marginal)")
        }
    }

    /// Contradicting evidence never produces NaN: a change off the road edge is a false alarm, and a branch with no
    /// probability left starts again from no knowledge.
    func testContradictions() {
        var e = LaneEstimator(laneCount: 3)
        e.anchor(lanes: [2], laneCount: 3)
        e.laneChange(.right)  // already in the rightmost lane
        XCTAssertEqual(e.estimate.lane, 2)
        var f = LaneEstimator(laneCount: 3)
        f.anchor(lanes: [0], laneCount: 3)
        for _ in 0..<50 { f.gps(lateral_m: 1e6, accuracy_m: 1) }  // ignored: far off any lane, only the outlier term
        f.keepOnly(lanes: [7])  // no such lane: ignored
        XCTAssertTrue(f.marginal.allSatisfy { $0.isFinite })
        XCTAssertEqual(f.marginal.reduce(0, +), 1, accuracy: 1e-9)
        f.gps(lateral_m: .nan, accuracy_m: 5)
        f.gps(lateral_m: 0, accuracy_m: 50)  // worse than maxAccuracy_m: ignored
        XCTAssertTrue(f.marginal.allSatisfy { $0.isFinite })
        var sure = LaneEstimator.Params(); sure.anchorReliability = 1
        var g = LaneEstimator(laneCount: 3, params: sure)
        g.anchor(lanes: [2], laneCount: 3)
        g.laneLeaves(on: .right)  // all the probability was in the lane that left: back to no knowledge
        XCTAssertEqual(g.marginal[0], 0.5, accuracy: 1e-9); XCTAssertEqual(g.laneCount, 2)
        XCTAssertNil(g.estimate.lane)
    }

    func testDisplayRuleBoundary() {
        XCTAssertEqual(LaneEstimate(probabilities: [0.2, 0.8]).lane, 1)
        XCTAssertNil(LaneEstimate(probabilities: [0.2001, 0.7999]).lane)
        XCTAssertNil(LaneEstimate(probabilities: []).lane)
    }

    func testLateralOffsetSign() {
        let a = GeoPoint(latitude: 36, longitude: -79)
        let east = GeoPoint(latitude: 36, longitude: -79 + 3.6 / (111_195 * cos(36 * Double.pi / 180)))
        XCTAssertEqual(LaneEstimator.lateralOffset(fix: east, snapped: a, bearing: 0), 3.6, accuracy: 0.01)   // heading north: right
        XCTAssertEqual(LaneEstimator.lateralOffset(fix: east, snapped: a, bearing: 180), -3.6, accuracy: 0.01) // heading south: left
        let north = GeoPoint(latitude: 36 + 2 / 111_195.0, longitude: -79)
        XCTAssertEqual(LaneEstimator.lateralOffset(fix: north, snapped: a, bearing: 90), -2, accuracy: 0.01)  // heading east: left
    }
}
