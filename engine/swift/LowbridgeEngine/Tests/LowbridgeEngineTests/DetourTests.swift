import XCTest
@testable import LowbridgeEngine

/// LB-063: detour minutes for many points from two searches, compared with a full re-route through each point.
final class DetourTests: XCTestCase {
    func gridEngine() throws -> Engine { let p = tmpPath("detours"); try grid().write(p); return try Engine(graphPath: p) }
    // Grid nodes (row r, col c) at (35.990 + 0.001 r, -78.900 + 0.001 c); every road piece takes 10 s. Route 0 -> 2 is the bottom row, 20 s.
    func at(_ r: Int, _ c: Int) -> Coordinate { Coordinate(lat: 35.990 + Double(r) * 0.001, lon: -78.900 + Double(c) * 0.001) }

    /// The speed-limit search (no turn costs): the grid's 10 s pieces are exact only without them (#198 made them the default).
    var plainReq: RouteRequest { var r = RouteRequest(origin: at(0, 0), destination: at(0, 2)); r.options = RouteOptions(intersection_costs: false); return r }

    func testGridDetoursAndOnRoute() throws {
        let e = try gridEngine()
        let route = try XCTUnwrap(e.route(plainReq).route)
        let d = try e.detours(route: route, points: [at(1, 0), at(1, 1), at(2, 2), at(0, 1), Coordinate(lat: 40, lon: -70)], request: plainReq, maxDetourS: 600)
        XCTAssertEqual(d[0]?.detour_s ?? -1, 20, accuracy: 0.01)   // up a block and back to the start junction
        XCTAssertEqual(d[1]?.detour_s ?? -1, 20, accuracy: 0.01)   // middle of the grid: out at 1, back at 1 (or 0 -> 3 -> 4 -> 1, 20 - 10)
        XCTAssertEqual(d[2]?.detour_s ?? -1, 40, accuracy: 0.01)
        XCTAssertEqual(d[3]?.detour_s, 0); XCTAssertEqual(d[3]?.on_route, true)
        XCTAssertNil(d[4])                                          // far from any road
        let capped = try e.detours(route: route, points: [at(1, 0), at(2, 2)], request: plainReq, maxDetourS: 30)
        XCTAssertNotNil(capped[0]); XCTAssertNil(capped[1])        // 40 s > 30 s
    }

    /// The detour of a point equals the re-route through it: route(origin -> P -> destination) - route(origin -> destination).
    func testGridMatchesReroute() throws {
        let e = try gridEngine()
        var req = RouteRequest(origin: at(0, 0), destination: at(2, 2))
        req.options = RouteOptions(intersection_costs: false)  // the grid pieces are exact without turn costs: compare the detours with the search without them (#198)
        let route = try XCTUnwrap(e.route(req).route)
        var pts: [Coordinate] = []
        for r in 0..<3 { for c in 0..<3 { pts.append(Coordinate(lat: at(r, c).lat + 0.0002, lon: at(r, c).lon + 0.0003)) } }
        let d = try e.detours(route: route, points: pts, request: req, maxDetourS: 600)
        for (i, p) in pts.enumerated() {
            var via = req; via.waypoints = [p]
            let full = try XCTUnwrap(e.route(via).route).duration_s - route.duration_s
            XCTAssertEqual(d[i]?.detour_s ?? -1, full, accuracy: 0.05, "point \(i)")
        }
    }

    /// Turn bans where the detour leaves or rejoins the route make the engine pay for them, exactly as a re-route does.
    func testTurnRestrictionsHold() throws {
        let plain = try gridEngine()
        var req0 = RouteRequest(origin: at(0, 0), destination: at(0, 2)); req0.options = RouteOptions(intersection_costs: false)
        let route0 = try XCTUnwrap(plain.route(req0).route)
        let pts = [Coordinate(lat: 35.991, lon: -78.8995), Coordinate(lat: 35.9915, lon: -78.899), Coordinate(lat: 35.9915, lon: -78.898), Coordinate(lat: 35.992, lon: -78.8995)]  // mid-road points
        let free = try plain.detours(route: route0, points: pts, request: req0, maxDetourS: 600).map { $0?.detour_s ?? -1 }
        var differs = 0
        // Ban a turn (a -> b -> c) for several triples of nodes along and off the route.
        for (a, b, c) in [(0, 1, 4), (1, 2, 5), (1, 4, 5), (1, 4, 3), (4, 5, 2), (5, 2, 1), (1, 4, 7), (2, 5, 8), (0, 3, 4), (3, 4, 7)] {
            var f = grid()
            let e1 = f.edges.firstIndex { $0.u == a && $0.v == b }!, e2 = f.edges.firstIndex { $0.u == b && $0.v == c }!
            f.restrictions = [[e1, e2]]
            let p = tmpPath("detours-restr"); try f.write(p)
            let e = try Engine(graphPath: p)
            var req = RouteRequest(origin: at(0, 0), destination: at(0, 2))
            req.options = RouteOptions(intersection_costs: false)  // as testGridMatchesReroute
            let route = try XCTUnwrap(e.route(req).route)
            let d = try e.detours(route: route, points: pts, request: req, maxDetourS: 600)
            for (i, pt) in pts.enumerated() {
                var via = req; via.waypoints = [pt]
                let full = try XCTUnwrap(e.route(via).route).duration_s - route.duration_s
                XCTAssertEqual(d[i]?.detour_s ?? -1, full, accuracy: 0.05, "ban \(a)->\(b)->\(c), point \(i)")
                if abs(full - free[i]) > 0.05 { differs += 1 }
            }
        }
        XCTAssertGreaterThan(differs, 0, "no ban changed any detour: the test does not exercise restrictions")
    }

    /// A ban over two junctions (a via way) walks the detour's parent chain. With turn costs that walk read past the end of the edge buffers,
    /// which crashed the app while it looked for stops along a trip (iPhone, Dec 17) and could miss the ban.
    func testViaWayRestrictionsHoldWithTurnCosts() throws {
        let pts = [Coordinate(lat: 35.991, lon: -78.8995), Coordinate(lat: 35.9915, lon: -78.899), Coordinate(lat: 35.9915, lon: -78.898), Coordinate(lat: 35.992, lon: -78.8995)]
        let free = try gridEngine()
        let plainRoute = try XCTUnwrap(free.route(RouteRequest(origin: at(0, 0), destination: at(0, 2))).route)
        let without = try free.detours(route: plainRoute, points: pts, maxDetourS: 600).map { $0?.detour_s ?? -1 }
        var differs = 0
        // Ban a -> b -> c -> d, for chains off the route and ones that leave it.
        for (a, b, c, d) in [(1, 4, 7, 8), (0, 3, 4, 7), (1, 4, 3, 6), (0, 1, 4, 7), (7, 4, 1, 2), (8, 7, 4, 1), (6, 3, 4, 1), (3, 4, 5, 2)] {
            var f = grid()
            let ids = [(a, b), (b, c), (c, d)].map { pair in f.edges.firstIndex { $0.u == pair.0 && $0.v == pair.1 }! }
            f.restrictions = [ids]
            let p = tmpPath("detours-viaway"); try f.write(p)
            let e = try Engine(graphPath: p)
            let req = RouteRequest(origin: at(0, 0), destination: at(0, 2))  // turn costs on, as in the app
            let route = try XCTUnwrap(e.route(req).route)
            let got = try e.detours(route: route, points: pts, request: req, maxDetourS: 600)
            for (i, pt) in pts.enumerated() {
                var via = req; via.waypoints = [pt]
                let full = try XCTUnwrap(e.route(via).route).duration_s - route.duration_s
                XCTAssertEqual(got[i]?.detour_s ?? -1, full, accuracy: 0.05, "ban \(a)->\(b)->\(c)->\(d), point \(i)")
                if abs((got[i]?.detour_s ?? -1) - without[i]) > 0.05 { differs += 1 }
            }
        }
        XCTAssertGreaterThan(differs, 0, "no ban changed any detour: the test does not exercise restrictions")
    }

    func testRouteWindowAndErrors() throws {
        let e = try gridEngine()
        let route = try XCTUnwrap(e.route(plainReq).route)
        // Window = second half of the route: a point behind the start of the window costs more.
        let all = try e.detours(route: route, points: [at(1, 0)], request: plainReq, maxDetourS: 600)
        let tail = try e.detours(route: route, points: [at(1, 0)], request: plainReq, maxDetourS: 600, alongRangeM: (route.distance_m / 2)...route.distance_m)
        XCTAssertEqual(all[0]?.detour_s ?? -1, 20, accuracy: 0.01)
        XCTAssertGreaterThan(tail[0]?.detour_s ?? 0, 20)
        var bare = route; bare.edge_ids = nil
        XCTAssertThrowsError(try e.detours(route: bare, points: [at(1, 0)], maxDetourS: 60)) { XCTAssertEqual(($0 as? RouteError)?.code, "invalid_request") }
        let c = CancelToken(); c.cancel()
        XCTAssertThrowsError(try e.detours(route: route, points: [at(1, 0)], maxDetourS: 60, cancel: c)) { XCTAssertEqual(($0 as? RouteError)?.code, "cancelled") }
    }

    /// #179: with an avoid option the search cost of a detour over a toll road includes the penalty (10x + 1 min per edge), the real
    /// clock time does not. Main road A - B - C (60 s each way per piece); a toll spur B <-> D of 60 s each way.
    func testRealMinutesExcludeAvoidPenalty() throws {
        var f = Fixture()
        f.nodes = [(35.90, -78.90), (35.91, -78.90), (35.92, -78.90), (35.91, -78.899)]
        f.road(0, 1, 60_000, name: "Main"); f.road(1, 2, 60_000, name: "Main")
        f.edge(1, 3, 60_000, name: "Toll Spur", flags: EdgeFlag.toll); f.edge(3, 1, 60_000, name: "Toll Spur", flags: EdgeFlag.toll)
        let p = tmpPath("realdetour"); try f.write(p)
        let e = try Engine(graphPath: p)
        let a = Coordinate(lat: 35.90, lon: -78.90), c = Coordinate(lat: 35.92, lon: -78.90), d = Coordinate(lat: 35.91, lon: -78.899)
        var req = RouteRequest(origin: a, destination: c)
        req.options = RouteOptions(intersection_costs: false)  // as testGridMatchesReroute
        let route = try XCTUnwrap(e.route(req).route)
        let plain = try e.detours(route: route, points: [d], request: req, maxDetourS: 3000)[0]
        XCTAssertEqual(plain?.detour_s ?? -1, 120, accuracy: 0.05)       // out and back, 60 s each way
        XCTAssertEqual(plain?.detour_real_s ?? -1, 120, accuracy: 0.05)  // no avoid option: cost == clock time
        req.options = RouteOptions(avoid_tolls: true, intersection_costs: false)
        let avoid = try XCTUnwrap(e.detours(route: route, points: [d], request: req, maxDetourS: 3000)[0])
        XCTAssertEqual(avoid.detour_s, 2 * (600 + 60), accuracy: 0.05)   // 660 s per toll edge in the search
        XCTAssertEqual(avoid.detour_real_s, 120, accuracy: 0.05)         // the clock still says 2 minutes
        // A point on the route and one reached without the toll spur have equal cost and clock time.
        let mid = Coordinate(lat: 35.905, lon: -78.90)
        let on = try XCTUnwrap(e.detours(route: route, points: [mid], request: req, maxDetourS: 3000)[0])
        XCTAssertEqual(on.detour_real_s, 0)
        // The same detour with the route itself unaffected by the option: re-route through the stop gives the real time.
        var via = req; via.waypoints = [d]
        XCTAssertEqual(try XCTUnwrap(e.route(via).route).duration_s - route.duration_s, avoid.detour_real_s, accuracy: 0.05)
    }

    /// Durham (committed graph): detours of nodes around two cross-town routes against full re-routes; never below the re-route,
    /// and equal for nearly all of them (the re-route may leave the route mid-edge at its start).
    func testDurhamMatchesReroute() throws { let r = try durhamVsReroute(intersections: false); print("DETOUR-TABLE plain \(r.map { String(format: "%.1f/%.1f", $0.0, $0.1) }.joined(separator: " "))") }

    /// LB-094: with turn and intersection costs the detour pays the same turns, signals and stops as the re-route, so it is within
    /// 10% of it (a few seconds where the re-route turns at the stop itself, which a detour does not count).
    func testDurhamMatchesRerouteWithIntersectionCosts() throws {
        let r = try durhamVsReroute(intersections: true)
        print("DETOUR-TABLE durham intersections=\(r.map { String(format: "%.1f/%.1f", $0.0, $0.1) }.joined(separator: " "))")
        let within = r.filter { abs($0.0 - $0.1) <= max(0.1 * $0.1, 3) }.count
        XCTAssertGreaterThanOrEqual(Double(within) / Double(r.count), 0.9, "\(within) of \(r.count) within 10%")
    }

    /// (detour, re-route) seconds per checked point.
    func durhamVsReroute(intersections: Bool) throws -> [(Double, Double)] {
        let e = try Engine(graphPath: CancelTests.graph)
        let g = e.graph
        let o = Coordinate(lat: g.coord(node: 0).lat, lon: g.coord(node: 0).lon)
        // Two far-apart nodes as origin and destination.
        var best: (Int, Int, Double) = (0, 0, 0)
        for k in stride(from: 0, to: g.nodeCount, by: max(g.nodeCount / 40, 1)) {
            let d = dist(g.coord(node: 0), g.coord(node: k)); if d > best.2 { best = (0, k, d) }
        }
        let a = o, b = Coordinate(lat: g.coord(node: best.1).lat, lon: g.coord(node: best.1).lon)
        var req = RouteRequest(origin: a, destination: b)
        req.options = RouteOptions(intersection_costs: intersections)  // costs on is the default (#198); off is the speed-limit search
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
        let d = try e.detours(route: route, points: pts, request: req, maxDetourS: 900)
        var checked = 0, equal = 0, rows: [(Double, Double)] = []
        for (i, p) in pts.enumerated() {
            guard let di = d[i] else { continue }
            var via = req; via.waypoints = [p]
            guard let r = e.route(via).route else { continue }
            let full = max(r.duration_s - route.duration_s, 0)
            checked += 1
            rows.append((di.detour_s, full))
            if intersections { continue }
            XCTAssertGreaterThanOrEqual(di.detour_s, full - 0.05, "point \(i) is cheaper than a re-route")
            if abs(di.detour_s - full) < 0.05 { equal += 1 }
        }
        XCTAssertGreaterThan(checked, 15)
        if !intersections { XCTAssertGreaterThanOrEqual(Double(equal) / Double(checked), 0.9, "\(equal) of \(checked) equal") }
        return rows
    }
}
