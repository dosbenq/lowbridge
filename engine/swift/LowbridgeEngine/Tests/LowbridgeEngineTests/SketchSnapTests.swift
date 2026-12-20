import XCTest
@testable import LowbridgeEngine

/// PL-2. Two parallel two-way roads 3 km apart (south S0-S3, north N0-N3), joined at both ends; the sketch is drawn
/// near the south road, 200 m off it, and must be snapped onto it, not onto the north road or the connectors.
final class SketchSnapTests: XCTestCase {
    func testSnapsToTheNearbyRoad() throws {
        var f = Fixture()
        let lat = 35.99, mPerLat = 111_195.0, mPerLon = 111_195 * cos(lat * .pi / 180)
        let lon0 = -78.9
        let north = lat + 3000 / mPerLat
        func dm(_ a: Int, _ b: Int) -> UInt32 {
            let (p, q) = (f.nodes[a], f.nodes[b])
            return UInt32(10 * hypot((p.0 - q.0) * mPerLat, (p.1 - q.1) * mPerLon))
        }
        var nodes: [(Double, Double)] = []
        for row in [lat, north] { for i in 0..<4 { nodes.append((row, lon0 + Double(i) * 1000 / mPerLon)) } }
        f.nodes = nodes
        for i in 0..<3 { f.road(i, i + 1, dm(i, i + 1)); f.road(4 + i, 5 + i, dm(4 + i, 5 + i)) }
        f.road(0, 4, dm(0, 4)); f.road(3, 7, dm(3, 7))
        let p = tmpPath("sketchsnap"); try f.write(p)
        let eng = try Engine(graphPath: p)
        let sketch = (0...30).map { [lat + 200 / mPerLat, lon0 + Double($0) * 100 / mPerLon] }  // 3 km east, 200 m north of the south road
        let r = eng.snapSketch(sketch)
        XCTAssertGreaterThanOrEqual(r.relaxLevel, 0)
        XCTAssertFalse(r.points.isEmpty)
        for q in r.points { XCTAssertEqual(q[0], lat, accuracy: 5 / mPerLat, "off the south road") }
        XCTAssertEqual(r.routeLength_m, 3000, accuracy: 60)
    }
}
