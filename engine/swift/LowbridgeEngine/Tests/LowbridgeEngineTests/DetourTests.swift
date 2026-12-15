import XCTest
@testable import LowbridgeEngine

/// LB-063: detour minutes for many points from two searches, compared with a full re-route through each point.
final class DetourTests: XCTestCase {
    func gridEngine() throws -> Engine { let p = tmpPath("detours"); try grid().write(p); return try Engine(graphPath: p) }
    // Grid nodes (row r, col c) at (35.990 + 0.001 r, -78.900 + 0.001 c); every road piece takes 10 s. Route 0 -> 2 is the bottom row, 20 s.
    func at(_ r: Int, _ c: Int) -> Coordinate { Coordinate(lat: 35.990 + Double(r) * 0.001, lon: -78.900 + Double(c) * 0.001) }

    func testGridDetoursAndOnRoute() throws {
        let e = try gridEngine()
        let route = try XCTUnwrap(e.route(RouteRequest(origin: at(0, 0), destination: at(0, 2))).route)
        let d = try e.detours(route: route, points: [at(1, 0), at(1, 1), at(2, 2), at(0, 1), Coordinate(lat: 40, lon: -70)], maxDetourS: 600)
        XCTAssertEqual(d[0]?.detour_s ?? -1, 20, accuracy: 0.01)   // up a block and back to the start junction
        XCTAssertEqual(d[1]?.detour_s ?? -1, 20, accuracy: 0.01)   // middle of the grid: out at 1, back at 1 (or 0 -> 3 -> 4 -> 1, 20 - 10)
        XCTAssertEqual(d[2]?.detour_s ?? -1, 40, accuracy: 0.01)
        XCTAssertEqual(d[3]?.detour_s, 0); XCTAssertEqual(d[3]?.on_route, true)
        XCTAssertNil(d[4])                                          // far from any road
        let capped = try e.detours(route: route, points: [at(1, 0), at(2, 2)], maxDetourS: 30)
        XCTAssertNotNil(capped[0]); XCTAssertNil(capped[1])        // 40 s > 30 s
    }

    /// The detour of a point equals the re-route through it: route(origin -> P -> destination) - route(origin -> destination).
    func testGridMatchesReroute() throws {
        let e = try gridEngine()
        let req = RouteRequest(origin: at(0, 0), destination: at(2, 2))
        let route = try XCTUnwrap(e.route(req).route)
        var pts: [Coordinate] = []
        for r in 0..<3 { for c in 0..<3 { pts.append(Coordinate(lat: at(r, c).lat + 0.0002, lon: at(r, c).lon + 0.0003)) } }
        let d = try e.detours(route: route, points: pts, maxDetourS: 600)
        for (i, p) in pts.enumerated() {
            var via = req; via.waypoints = [p]
            let full = try XCTUnwrap(e.route(via).route).duration_s - route.duration_s
            XCTAssertEqual(d[i]?.detour_s ?? -1, full, accuracy: 0.05, "point \(i)")
        }
    }

    /// Turn bans where the detour leaves or rejoins the route make the engine pay for them, exactly as a re-route does.
    func testTurnRestrictionsHold() throws {
        let plain = try gridEngine()
        let route0 = try XCTUnwrap(plain.route(RouteRequest(origin: at(0, 0), destination: at(0, 2))).route)
        let pts = [Coordinate(lat: 35.991, lon: -78.8995), Coordinate(lat: 35.9915, lon: -78.899), Coordinate(lat: 35.9915, lon: -78.898), Coordinate(lat: 35.992, lon: -78.8995)]  // mid-road points
        let free = try plain.detours(route: route0, points: pts, maxDetourS: 600).map { $0?.detour_s ?? -1 }
        var differs = 0
        // Ban a turn (a -> b -> c) for several triples of nodes along and off the route.
        for (a, b, c) in [(0, 1, 4), (1, 2, 5), (1, 4, 5), (1, 4, 3), (4, 5, 2), (5, 2, 1), (1, 4, 7), (2, 5, 8), (0, 3, 4), (3, 4, 7)] {
            var f = grid()
            let e1 = f.edges.firstIndex { $0.u == a && $0.v == b }!, e2 = f.edges.firstIndex { $0.u == b && $0.v == c }!
            f.restrictions = [[e1, e2]]
            let p = tmpPath("detours-restr"); try f.write(p)
            let e = try Engine(graphPath: p)
            let req = RouteRequest(origin: at(0, 0), destination: at(0, 2))
            let route = try XCTUnwrap(e.route(req).route)
            let d = try e.detours(route: route, points: pts, maxDetourS: 600)
            for (i, pt) in pts.enumerated() {
                var via = req; via.waypoints = [pt]
                let full = try XCTUnwrap(e.route(via).route).duration_s - route.duration_s
                XCTAssertEqual(d[i]?.detour_s ?? -1, full, accuracy: 0.05, "ban \(a)->\(b)->\(c), point \(i)")
                if abs(full - free[i]) > 0.05 { differs += 1 }
            }
        }
        XCTAssertGreaterThan(differs, 0, "no ban changed any detour: the test does not exercise restrictions")
    }

    func testRouteWindowAndErrors() throws {
        let e = try gridEngine()
        let route = try XCTUnwrap(e.route(RouteRequest(origin: at(0, 0), destination: at(0, 2))).route)
        // Window = second half of the route: a point behind the start of the window costs more.
        let all = try e.detours(route: route, points: [at(1, 0)], maxDetourS: 600)
        let tail = try e.detours(route: route, points: [at(1, 0)], maxDetourS: 600, alongRangeM: (route.distance_m / 2)...route.distance_m)
        XCTAssertEqual(all[0]?.detour_s ?? -1, 20, accuracy: 0.01)
        XCTAssertGreaterThan(tail[0]?.detour_s ?? 0, 20)
        var bare = route; bare.edge_ids = nil
        XCTAssertThrowsError(try e.detours(route: bare, points: [at(1, 0)], maxDetourS: 60)) { XCTAssertEqual(($0 as? RouteError)?.code, "invalid_request") }
        let c = CancelToken(); c.cancel()
        XCTAssertThrowsError(try e.detours(route: route, points: [at(1, 0)], maxDetourS: 60, cancel: c)) { XCTAssertEqual(($0 as? RouteError)?.code, "cancelled") }
    }

    /// Durham (committed graph): detours of nodes around two cross-town routes against full re-routes; never below the re-route,
    /// and equal for nearly all of them (the re-route may leave the route mid-edge at its start).
    func testDurhamMatchesReroute() throws {
        let e = try Engine(graphPath: CancelTests.graph)
        let g = e.graph
        let o = Coordinate(lat: g.coord(node: 0).lat, lon: g.coord(node: 0).lon)
        // Two far-apart nodes as origin and destination.
        var best: (Int, Int, Double) = (0, 0, 0)
        for k in stride(from: 0, to: g.nodeCount, by: max(g.nodeCount / 40, 1)) {
            let d = dist(g.coord(node: 0), g.coord(node: k)); if d > best.2 { best = (0, k, d) }
        }
        let a = o, b = Coordinate(lat: g.coord(node: best.1).lat, lon: g.coord(node: best.1).lon)
        let req = RouteRequest(origin: a, destination: b)
        let route = try XCTUnwrap(e.route(req).route)
        XCTAssertGreaterThan(route.distance_m, 3000)
        // Points: graph nodes within ~1.5 km of the route line, every 37th.
        let line = route.geometry.coordinates.map { LL(lat: $0[1], lon: $0[0]) }
        var pts: [Coordinate] = []
        for n in stride(from: 3, to: g.nodeCount, by: 37) {
            let c = g.coord(node: n)
            if line.contains(where: { dist($0, c) < 1500 }) { pts.append(Coordinate(lat: c.lat, lon: c.lon)) }
            if pts.count == 40 { break }
        }
        XCTAssertGreaterThan(pts.count, 20)
        let d = try e.detours(route: route, points: pts, maxDetourS: 900)
        var checked = 0, equal = 0
        for (i, p) in pts.enumerated() {
            guard let di = d[i] else { continue }
            var via = req; via.waypoints = [p]
            guard let r = e.route(via).route else { continue }
            let full = max(r.duration_s - route.duration_s, 0)
            checked += 1
            XCTAssertGreaterThanOrEqual(di.detour_s, full - 0.05, "point \(i) is cheaper than a re-route")
            if abs(di.detour_s - full) < 0.05 { equal += 1 }
        }
        XCTAssertGreaterThan(checked, 15)
        XCTAssertGreaterThanOrEqual(Double(equal) / Double(checked), 0.9, "\(equal) of \(checked) equal")
    }
}
