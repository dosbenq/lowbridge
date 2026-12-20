import XCTest
@testable import LowbridgeSketch

final class SimplifierTests: XCTestCase {
    /// A point `east` metres east and `north` metres north of a Raleigh-ish origin.
    private func pt(_ east: Double, _ north: Double) -> SketchPoint {
        let lat0 = 35.78, lon0 = -78.64, m = 6_371_008.8 * Double.pi / 180
        return SketchPoint(lat: lat0 + north / m, lon: lon0 + east / (m * cos(lat0 * Double.pi / 180)))
    }

    func testStraightLineCollapsesToEndpoints() {
        let line = (0...200).map { pt(Double($0) * 10, Double($0) * 5) }  // 200 points, 2.2 km
        let out = StrokeSimplifier.simplify(line)
        XCTAssertEqual(out, [line.first!, line.last!])
    }

    func testEndpointsAlwaysKept() {
        let zig = (0..<60).map { pt(Double($0) * 40, $0 % 2 == 0 ? 0 : 300) }
        for tol in [1.0, 50, 500, 5000] {
            let out = StrokeSimplifier.simplify(zig, toleranceMetres: tol)
            XCTAssertEqual(out.first, zig.first)
            XCTAssertEqual(out.last, zig.last)
            XCTAssertGreaterThanOrEqual(out.count, 2)
        }
    }

    func testToleranceDecidesWhetherABumpSurvives() {
        // 1 km east, with one point 80 m off the line in the middle.
        var path = (0...20).map { pt(Double($0) * 50, 0) }
        path[10] = pt(500, 80)
        let tight = StrokeSimplifier.simplify(path, toleranceMetres: 50)
        XCTAssertTrue(tight.contains(path[10]))  // bump kept (its neighbours are then 72 m off the shortened chords, so they stay too)
        XCTAssertGreaterThan(tight.count, 2)
        XCTAssertEqual(StrokeSimplifier.simplify(path, toleranceMetres: 100).count, 2)  // bump dropped
    }

    func testDroppedPointsStayWithinToleranceOfTheResult() {
        // A wobbly arc: every dropped point must be within tolerance of the simplified line.
        let arc = (0...300).map { i -> SketchPoint in
            let t = Double(i) / 300 * Double.pi
            return pt(2000 * cos(t) + 15 * sin(Double(i) * 1.7), 2000 * sin(t) + 15 * cos(Double(i) * 2.3))
        }
        for tol in [20.0, 50, 150] {
            let out = StrokeSimplifier.simplify(arc, toleranceMetres: tol, minSpacingMetres: 0)
            XCTAssertLessThan(out.count, arc.count)
            let plane = StrokeSimplifier.Plane(arc)
            let line = out.map(plane.project)
            for p in arc.map(plane.project) {
                let d = zip(line, line.dropFirst()).map { StrokeSimplifier.distanceToSegment(p, $0, $1) }.min()!
                XCTAssertLessThanOrEqual(d, tol + 0.01, "tolerance \(tol)")
            }
        }
    }

    func testClosedLoopKeepsItsShape() {
        let loop = (0...120).map { i -> SketchPoint in
            let t = Double(i) / 120 * 2 * Double.pi
            return pt(1000 * cos(t), 1000 * sin(t))
        }
        XCTAssertEqual(loop.first, loop.last)
        let out = StrokeSimplifier.simplify(loop, toleranceMetres: 50)
        XCTAssertEqual(out.first, out.last)  // still closed
        XCTAssertGreaterThanOrEqual(out.count, 8)  // not collapsed to the start point
        XCTAssertLessThan(out.count, 60)
        // Roughly circular: every vertex is on the 1 km circle.
        for p in out.dropLast() { XCTAssertEqual(StrokeSimplifier.metres(p, pt(0, 0)), 1000, accuracy: 5) }
    }

    func testNearDuplicatesAreDropped() {
        var pts: [SketchPoint] = []
        for i in 0..<10 { for j in 0..<5 { pts.append(pt(Double(i) * 100 + Double(j) * 0.5, 0)) } }  // 5 touches within 2 m, every 100 m
        let spaced = StrokeSimplifier.dropNearDuplicates(pts, minSpacingMetres: 5)
        XCTAssertEqual(spaced.count, 11)  // one per 100 m step, plus the final point
        XCTAssertEqual(spaced.first, pts.first)
        XCTAssertEqual(spaced.last, pts.last)
    }

    func testShortInputsPassThrough() {
        XCTAssertEqual(StrokeSimplifier.simplify([]), [])
        XCTAssertEqual(StrokeSimplifier.simplify([pt(0, 0)]).count, 1)
        XCTAssertEqual(StrokeSimplifier.simplify([pt(0, 0), pt(1, 1)]).count, 2)
    }

    func testZeroToleranceKeepsEverythingAfterDedupe() {
        let pts = (0..<20).map { pt(Double($0) * 30, Double($0 % 3) * 7) }
        XCTAssertEqual(StrokeSimplifier.simplify(pts, toleranceMetres: 0, minSpacingMetres: 0).count, 20)
    }

    func testLongStrokeDoesNotOverflowTheStack() {
        let pts = (0..<20_000).map { pt(Double($0) * 5, sin(Double($0) / 50) * 200) }
        XCTAssertGreaterThan(StrokeSimplifier.simplify(pts).count, 10)
    }
}
