import XCTest
@testable import LowbridgeEngine

/// PL-2. Two parallel two-way roads 3 km apart (south S0-S3, north N0-N3), joined at both ends; the sketch is drawn
/// near the south road, 200 m off it, and must be snapped onto it, not onto the north road or the connectors.
final class SketchSnapTests: XCTestCase {
    let lat = 35.99, mPerLat = 111_195.0, lon0 = -78.9
    var mPerLon: Double { 111_195 * cos(lat * .pi / 180) }

    /// Two parallel roads (see above) and a sketch 200 m north of the south road.
    func parallelRoads() throws -> (Engine, [[Double]]) {
        var f = Fixture()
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
        let sketch = (0...30).map { [lat + 200 / mPerLat, lon0 + Double($0) * 100 / mPerLon] }
        return (try Engine(graphPath: p), sketch)
    }

    /// The river fixture below: the only crossing is a bridge 3 km south of the sketch.
    func riverRoads() throws -> (Engine, [[Double]]) {
        var f = Fixture()
        func at(_ xKm: Double, _ yKm: Double) -> (Double, Double) { (lat + yKm * 1000 / mPerLat, lon0 + xKm * 1000 / mPerLon) }
        f.nodes = [at(-4, 0), at(1, 0), at(2, 0), at(7, 0), at(1, -3), at(2, -3)]
        func dm(_ a: Int, _ b: Int) -> UInt32 {
            let (p, q) = (f.nodes[a], f.nodes[b])
            return UInt32(10 * hypot((p.0 - q.0) * mPerLat, (p.1 - q.1) * mPerLon))
        }
        for (a, b) in [(0, 1), (2, 3), (1, 4), (4, 5), (5, 2)] { f.road(a, b, dm(a, b)) }
        let p = tmpPath("sketchpocket"); try f.write(p)
        let sketch = (0...110).map { [lat + 100 / mPerLat, lon0 + (Double($0) * 100 - 4000) / mPerLon] }
        return (try Engine(graphPath: p), sketch)
    }

    func testSnapsToTheNearbyRoad() throws {
        let (eng, sketch) = try parallelRoads()
        let r = eng.snapSketch(sketch)
        XCTAssertGreaterThanOrEqual(r.relaxLevel, 0)
        XCTAssertFalse(r.points.isEmpty)
        for q in r.points { XCTAssertEqual(q[0], lat, accuracy: 5 / mPerLat, "off the south road") }
        XCTAssertEqual(r.routeLength_m, 3000, accuracy: 60)
        XCTAssertFalse(r.timedOut)
        XCTAssertTrue(r.levels[0].heuristic, "the first attempt runs A*")
    }

    /// The river: the narrow attempts after the first are skipped by the walk; the route is found once the corridor reaches the bridge road.
    func testDetourRoundABarrierSkipsPockets() throws {
        let (eng, sketch) = try riverRoads()
        let r = eng.snapSketch(sketch)
        XCTAssertEqual(r.relaxLevel, 6)
        XCTAssertEqual(r.levels.prefix(6).map { $0.skipped }, [false] + [Bool](repeating: true, count: 5), "level 0 is searched; levels 1 to 5 are skipped by the walk")
        XCTAssertFalse(r.points.isEmpty)
        XCTAssertEqual(r.routeLength_m, 17000, accuracy: 250)
    }

    /// A* with the relaxed-problem heuristic is exact: same route as plain Dijkstra, on both fixtures.
    func testAStarFindsTheSameRouteAsDijkstra() throws {
        for (eng, sketch) in [try parallelRoads(), try riverRoads()] {
            var plain = SketchSnapParams(); plain.astar = false
            let a = eng.snapSketch(sketch), d = eng.snapSketch(sketch, params: plain)
            XCTAssertEqual(a.relaxLevel, d.relaxLevel)
            XCTAssertEqual(a.edges, d.edges)
            XCTAssertEqual(a.routeLength_m, d.routeLength_m, accuracy: 0.5)
            XCTAssertTrue(a.levels.contains { $0.heuristic })
            XCTAssertFalse(d.levels.contains { $0.heuristic })
            XCTAssertLessThanOrEqual(a.states, d.states, "A* never expands more states than Dijkstra with an exact-or-weaker heuristic")
        }
    }

    /// The heuristic proves a pocket has no way out of it: level 0 of the river is rejected without expanding a state.
    func testHeuristicRejectsPocketAtOnce() throws {
        let (eng, sketch) = try riverRoads()
        let r = eng.snapSketch(sketch)
        XCTAssertFalse(r.levels[0].found)
        XCTAssertEqual(r.levels[0].expanded, 0)
        XCTAssertTrue(r.levels[0].heuristic)
    }

    /// A zero time limit stops at the first check: no route, `timedOut`, and no attempt is made to finish.
    func testZeroTimeLimitStops() throws {
        let (eng, sketch) = try parallelRoads()
        var p = SketchSnapParams(); p.timeLimit_s = 0
        let r = eng.snapSketch(sketch, params: p)
        XCTAssertTrue(r.timedOut)
        XCTAssertEqual(r.relaxLevel, -1)
        XCTAssertTrue(r.points.isEmpty)
    }

    /// An attempt that runs out of states is abandoned and the next, wider corridor is tried (the clock-free form of the attempt time limit).
    /// With a budget of one state the 1.4 km corridor needs a second state and times out, while the 1.61 km one (pass 1035 m) reaches the end of the sketch in one.
    func testTimedOutAttemptFallsBackToWiderCorridor() throws {
        let (eng, sketch) = try parallelRoads()
        var p = SketchSnapParams(); p.attemptMaxStates = 1; p.relax = [1, 1.15, 1.3]
        let r = eng.snapSketch(sketch, params: p)
        XCTAssertTrue(r.levels[0].timedOut)
        XCTAssertFalse(r.levels[0].found)
        XCTAssertEqual(r.relaxLevel, 1, "the retry with the wider corridor found the route")
        XCTAssertFalse(r.timedOut, "a route was found, so the snap did not time out")
        XCTAssertEqual(r.routeLength_m, 2000, accuracy: 60, "it stops once within the wider pass radius (1035 m) of the last anchor")
        // No budget at all: every attempt, the wide-lag one included, times out and the result says so.
        p.attemptMaxStates = 0
        let none = eng.snapSketch(sketch, params: p)
        XCTAssertEqual(none.levels.count, 4)
        XCTAssertTrue(none.levels.allSatisfy { $0.timedOut && !$0.found })
        XCTAssertTrue(none.timedOut)
        XCTAssertEqual(none.relaxLevel, -1)
        // Room for the whole search: level 0 succeeds.
        p.attemptMaxStates = 100_000
        let ok = eng.snapSketch(sketch, params: p)
        XCTAssertEqual(ok.relaxLevel, 0)
        XCTAssertFalse(ok.timedOut)
    }
}
