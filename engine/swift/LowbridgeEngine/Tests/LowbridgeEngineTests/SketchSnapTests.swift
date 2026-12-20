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

    /// A "river" between x = 1 km and 2 km (roads run from -4 to 1 and from 2 to 7 km): the only way across is a bridge 3 km south of the sketch, outside the 1.4 km corridor.
    /// The corridor network from the start is a pocket (the west half), so the narrow attempts after the first must be skipped by the cheap walk
    /// and the route found once the corridor reaches the bridge road (3.5 km at relax 2.5).
    func testDetourRoundABarrierSkipsPockets() throws {
        var f = Fixture()
        let lat = 35.99, mPerLat = 111_195.0, mPerLon = 111_195 * cos(lat * .pi / 180)
        let lon0 = -78.9
        func at(_ xKm: Double, _ yKm: Double) -> (Double, Double) { (lat + yKm * 1000 / mPerLat, lon0 + xKm * 1000 / mPerLon) }
        // 0..3 on the sketch line y = 0 (no road between 1 and 2); 4 and 5 on the bridge road y = -3 km.
        f.nodes = [at(-4, 0), at(1, 0), at(2, 0), at(7, 0), at(1, -3), at(2, -3)]
        func dm(_ a: Int, _ b: Int) -> UInt32 {
            let (p, q) = (f.nodes[a], f.nodes[b])
            return UInt32(10 * hypot((p.0 - q.0) * mPerLat, (p.1 - q.1) * mPerLon))
        }
        for (a, b) in [(0, 1), (2, 3), (1, 4), (4, 5), (5, 2)] { f.road(a, b, dm(a, b)) }
        let p = tmpPath("sketchpocket"); try f.write(p)
        let eng = try Engine(graphPath: p)
        let sketch = (0...110).map { [lat + 100 / mPerLat, lon0 + (Double($0) * 100 - 4000) / mPerLon] }  // x from -4 to 7 km
        let r = eng.snapSketch(sketch)
        XCTAssertEqual(r.relaxLevel, 6)
        XCTAssertEqual(r.levels.prefix(6).map { $0.skipped }, [false] + [Bool](repeating: true, count: 5), "level 0 is searched; levels 1 to 5 are skipped by the walk")
        XCTAssertFalse(r.points.isEmpty)
        XCTAssertEqual(r.routeLength_m, 17000, accuracy: 250)
    }
}
