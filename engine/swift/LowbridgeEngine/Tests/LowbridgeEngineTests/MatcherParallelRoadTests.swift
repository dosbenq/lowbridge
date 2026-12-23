import Foundation
import XCTest
@testable import LowbridgeEngine

/// NAV-17 (US-24): an elevated highway over a frontage road. On the Durham graph, find a motorway or trunk edge with a lower-class road
/// running beside it in the same direction within 12 to 40 m, then drive the highway at highway speed with GPS error that pulls the fixes
/// toward the frontage road. The matcher should stay on the highway.
final class MatcherParallelRoadTests: XCTestCase {
    struct Pair { let hwy: Int, side: Int, off_m: Double }

    func pairs(_ g: Graph, _ m: MapMatcher, limit: Int) -> [Pair] {
        var out: [Pair] = []
        for e in 0..<g.edgeCount where g.roadClass(e) <= 1 && g.lengthM(e) >= 250 && g.speedKmh(e) >= 90 {
            let mid = m.locate(edge: e, frac: 0.5)
            for c in m.roads(near: mid.lat, mid.lon, radius_m: 40) where c.edge != e && g.roadClass(c.edge) >= 2 && c.edge != g.twin(e) && c.distance_m >= 12 {
                let side = m.locate(edge: c.edge, frac: c.frac)
                if MapMatcher.angle(side.bearing_deg, mid.bearing_deg) < 15 { out.append(Pair(hwy: e, side: c.edge, off_m: c.distance_m)); break }
            }
            if out.count >= limit { break }
        }
        return out
    }

    func testHighwayBesideAFrontageRoadStaysOnTheHighway() throws {
        let g = CellTests.whole.graph, m = CellTests.whole.makeMatcher()
        let ps = pairs(g, m, limit: 12)
        try XCTSkipIf(ps.isEmpty, "no highway with a parallel lower road on this graph")
        var onHwy = 0, total = 0, rng = SystemRandomNumberGenerator()
        _ = rng
        var seed: UInt64 = 7
        func noise() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(Int64(bitPattern: seed >> 11) % 2001) / 2001 }  // -1...1
        for p in ps {
            let mm = CellTests.whole.makeMatcher()
            let len = g.lengthM(p.hwy)
            var d = 0.0, t = 0.0
            while d < len {
                let on = mm.locate(edge: p.hwy, frac: d / len), side = mm.locate(edge: p.side, frac: 0.5)
                // pull 60% of the way to the frontage road's side, plus 6 m of noise
                let toward = (side.lat - on.lat, side.lon - on.lon), n = hypot(toward.0 * 110_574, toward.1 * 111_320 * cos(on.lat * .pi / 180))
                let k = n > 0 ? min(p.off_m * 0.6, n) / n : 0
                let fix = GPSFix(lat: on.lat + toward.0 * k + noise() * 6 / 110_574, lon: on.lon + toward.1 * k + noise() * 6 / 111_320, course_deg: on.bearing_deg,
                                 speed_mps: 28, time_s: t)
                if let r = mm.update(fix), t >= 5 { total += 1; if g.roadClass(r.edge) <= 1 { onHwy += 1 } }
                d += 28; t += 1
            }
        }
        print("MATCH_PARALLEL pairs \(ps.count), fixes \(total), on the highway \(onHwy)")
        XCTAssertGreaterThan(total, 10)
        XCTAssertGreaterThanOrEqual(Double(onHwy) / Double(max(total, 1)), 0.9)
    }
}
