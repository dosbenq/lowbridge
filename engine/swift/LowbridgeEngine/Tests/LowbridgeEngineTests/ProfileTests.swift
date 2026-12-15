import XCTest
@testable import LowbridgeEngine

/// Curvature and gradient sections (graph.md v1.3) are optional and read-only: routing is unchanged.
final class ProfileTests: XCTestCase {
    func testCurvatureAndGradientReadInTravelOrder() throws {
        var f = Fixture(); f.minor = 3
        f.nodes = [(35.99, -78.90), (35.99, -78.89), (35.99, -78.88)]
        // Two-way road 0-1 (1000 m, three shape points: stored once, the twin reads it reversed); one-way 1->2 (2000 m).
        _ = f.road(0, 1, 1000, shape: [(35.9901, -78.897), (35.9902, -78.895), (35.9901, -78.892)])
        f.edge(1, 2, 2000)
        // file edge order: 0->1, 1->0, 1->2. Codes: 1 = radius 1000 m, 127 = radius 10 m, negative = left.
        f.curvature = [1, 64, -127]
        f.gradient = [10, 11,  // 0->1: two steps, +5.0 %, +5.5 %
                      -11, -10,  // 1->0: the same road the other way
                      0, -128, 20, 127]  // 1->2: four steps, flat, unknown, +10 %, +63.5 %
        let p = tmpPath("profile"); try f.write(p)
        let g = try Graph(path: p)
        XCTAssertEqual(g.curvature(0).map { $0 * 1000 }.map { ($0 * 100).rounded() / 100 }[0], 1.0)
        XCTAssertEqual(g.curvature(0)[2], -0.1, accuracy: 1e-9)           // code -127 = 10 m radius to the left
        XCTAssertEqual(g.curvature(1).map { $0 < 0 }, [false, true, true])  // reversed order and negated
        XCTAssertEqual(g.curvature(1)[0], 0.1, accuracy: 1e-9)
        XCTAssertEqual(g.curvature(2), [])                                  // no shape points
        XCTAssertEqual(g.gradient(0)!.map { $0! }, [5.0, 5.5])
        XCTAssertEqual(g.gradient(1)!.map { $0! }, [-5.5, -5.0])
        XCTAssertEqual(g.gradient(2)!.map { $0 ?? .nan }.map { $0.isNaN ? -999 : $0 }, [0, -999, 10, 63.5])
        // A 1.2 file has neither: no curvature, nil gradient.
        f.minor = 2; f.curvature = []; f.gradient = []
        try f.write(p)
        let old = try Graph(path: p)
        XCTAssertEqual(old.curvature(0), [])
        XCTAssertNil(old.gradient(0))
    }
}
