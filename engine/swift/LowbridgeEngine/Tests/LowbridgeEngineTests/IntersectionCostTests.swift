import Foundation
import XCTest
@testable import LowbridgeEngine

/// Four-way junction at node 0 with arms N (1), E (2), S (3), W (4), all two-way, 10 s each way.
/// `ns` and `ew` are the road classes of the two roads.
func plus(country: String = "US", ns: UInt8 = 6, ew: UInt8 = 6) -> (Fixture, [String: Int]) {
    var f = Fixture()
    f.country = country
    f.nodes = [(36.0, -79.0), (36.001, -79.0), (36.0, -78.9988), (35.999, -79.0), (36.0, -79.0012)]
    var e: [String: Int] = [:]
    for (arm, name) in [(1, "N"), (2, "E"), (3, "S"), (4, "W")] {
        let (out, back) = f.road(0, arm, 10_000)
        let rc = name == "N" || name == "S" ? ns : ew
        f.edges[out].roadClass = rc; f.edges[back].roadClass = rc
        f.edges[out].way = UInt64(100 + arm); f.edges[back].way = UInt64(100 + arm)
        e["0" + name] = out; e[name + "0"] = back
    }
    return (f, e)
}

final class IntersectionCostTests: XCTestCase {
    func model(_ f: Fixture, _ p: IntersectionParams = .init(), _ name: String = #function) throws -> (IntersectionModel, Graph) {
        let path = tmpPath(name); try f.write(path)
        let g = try Graph(path: path)
        return (IntersectionModel(g, p), g)
    }

    func testTurnCostsByAngleAndSideOfTheRoad() throws {
        let (f, e) = plus(), id = f.ids
        let (m, _) = try model(f)
        func turn(_ a: String, _ b: String) -> Double { m.turnCost(from: id[e[a]!], to: id[e[b]!]) }
        XCTAssertTrue(m.rightHand)
        let straight = turn("S0", "0N"), right = turn("S0", "0E"), left = turn("S0", "0W"), back = turn("S0", "0S")
        XCTAssertLessThan(straight, 0.1)
        XCTAssertGreaterThan(right, 1); XCTAssertGreaterThan(left, right + 2)  // left across oncoming traffic > right
        XCTAssertGreaterThan(back, left + 15)                                  // U-turn: angle cost + u_turn_s
        // Same from every approach (the table depends on the angle only).
        XCTAssertEqual(turn("E0", "0N"), right, accuracy: 0.3); XCTAssertEqual(turn("E0", "0S"), left, accuracy: 0.3)
        // Left-hand traffic (graph METADATA.country) mirrors it, and so does an explicit driving_side.
        let (gb, _) = try model(plus(country: "GB").0)
        XCTAssertFalse(gb.rightHand)
        XCTAssertEqual(gb.turnCost(from: id[e["S0"]!], to: id[e["0W"]!]), right, accuracy: 0.3)
        XCTAssertEqual(gb.turnCost(from: id[e["S0"]!], to: id[e["0E"]!]), left, accuracy: 0.3)
        var p = IntersectionParams(); p.driving_side = "left"
        XCTAssertFalse(try model(f, p).0.rightHand)
    }

    func testBendIsFreeAndTurningRoundMidRoadIsNotAllowed() throws {
        var f = Fixture()
        f.nodes = [(36.0, -79.0), (36.001, -79.0), (36.001, -78.9988)]  // north, then a 90 degree bend east
        let (a, aBack) = f.road(0, 1, 10_000), (b, bBack) = f.road(1, 2, 10_000)
        let id = f.ids, (m, _) = try model(f)
        XCTAssertEqual(m.turnCost(from: id[a], to: id[b]), 0)            // a bend: no junction, no turn cost
        XCTAssertEqual(m.turnMs(id[a], id[aBack]), TurnFn.forbidden)     // no U-turn mid-road
        XCTAssertGreaterThan(m.turnCost(from: id[b], to: id[bBack]), 20) // at the dead end it is the only way on
    }

    func testJunctionDelaysAreDirectionAware() throws {
        var (f, e) = plus(ns: 2, ew: 6)  // primary north-south, residential east-west
        f.features = [(e["S0"]!, 0.9, 3, 1, ""),          // signal for northbound traffic only
                      (e["E0"]!, 1.0, 1, 0, ""), (e["W0"]!, 1.0, 1, 0, ""), (e["N0"]!, 1.0, 1, 0, ""),  // untagged stop at the junction
                      (e["0N"]!, 0.2, 2, 0, ""), (e["0E"]!, 0.8, 2, 0, "")]  // untagged give-way inside an edge: near which end?
        var p = IntersectionParams()
        p.traffic_signals_s = 9; p.stop_s = 6; p.give_way_s = 3; p.rural_time_factor = [:]
        let id = f.ids, (m, _) = try model(f, p), w = m.baseCosts().wt
        func s(_ k: String) -> Double { Double(w[id[e[k]!]]) / 1000 }
        XCTAssertEqual(s("S0"), 19)  // tagged forward: northbound pays
        XCTAssertEqual(s("0S"), 10)  // southbound does not
        XCTAssertEqual(s("E0"), 16); XCTAssertEqual(s("W0"), 16)  // the untagged stop belongs to the minor road
        XCTAssertEqual(s("N0"), 10)  // the primary road does not stop
        XCTAssertEqual(s("0N"), 10)  // give-way at 20% of 0->N is for traffic coming the other way
        XCTAssertEqual(s("0E"), 13)  // at 80% it is on this approach
        XCTAssertEqual(m.stats.signals, 1); XCTAssertEqual(m.stats.stops, 3)
    }

    func testRouteWithIntersectionCostsAddsTurnsDelaysAndStaysOptional() throws {
        var (f, e) = plus()
        f.features = [(e["S0"]!, 1.0, 3, 2, "")]
        let path = tmpPath(#function); try f.write(path)
        var p = IntersectionParams(); p.traffic_signals_s = 8
        let eng = try Engine(graphPath: path, intersectionParams: p)
        var req = RouteRequest(origin: Coordinate(lat: 35.9995, lon: -79.0), destination: Coordinate(lat: 36.0, lon: -79.0006))  // S arm to W arm: a left
        req.options = RouteOptions(intersection_costs: false)
        let plain = eng.route(req)
        let on = eng.route(req.withOptions(RouteOptions()))  // the default is on (#198)
        req.options = RouteOptions(intersection_costs: true)
        let r = eng.route(req)
        XCTAssertEqual(on.route?.duration_s, r.route?.duration_s)
        XCTAssertNil(plain.meta.intersection_costs); XCTAssertEqual(r.meta.intersection_costs, true)
        let left = eng.intersections.turnCost(from: f.ids[e["S0"]!], to: f.ids[e["0W"]!])
        XCTAssertEqual((r.route?.duration_s ?? 0) - (plain.route?.duration_s ?? 0), 8 + left, accuracy: 0.01)
        let mans = try XCTUnwrap(r.route?.maneuvers)
        XCTAssertEqual(mans.reduce(0) { $0 + $1.duration_s }, r.route!.duration_s, accuracy: 0.05 * Double(mans.count))
        XCTAssertEqual(eng.route(req).route?.duration_s, r.route?.duration_s)  // deterministic
    }

    /// Learned costs stay on top: their factors and signal penalty replace the base speeds and signal delay; the stop and
    /// give-way delays and the turn costs are added to them.
    func testLearnedCostModelAppliesOnTop() throws {
        var f = diamond()
        let top = f.edges.firstIndex { $0.u == 1 && $0.v == 3 }!, into1 = f.edges.firstIndex { $0.u == 0 && $0.v == 1 }!
        f.features = [(top, 1.0, 2, 1, ""), (into1, 1.0, 3, 2, "")]  // give-way at the end of 1->3; the signal at node 1
        let path = tmpPath(#function); try f.write(path)
        var p = IntersectionParams(); p.give_way_s = 4; p.traffic_signals_s = 30; p.minor_road_s_per_km = 0
        let eng = try Engine(graphPath: path, speedsPath: try speedsFile(), intersectionParams: p)
        func req(_ model: String?, _ ic: Bool) -> RouteRequest {
            var r = RouteRequest(origin: Coordinate(lat: 35.990, lon: -78.900), destination: Coordinate(lat: 35.990, lon: -78.898))
            r.departure_time = "2026-12-15T12:00:00-05:00"; r.options = RouteOptions(cost_model: model, intersection_costs: ic)
            return r
        }
        XCTAssertEqual(eng.route(req("learned", false)).route?.duration_s ?? 0, 158, accuracy: 0.01)
        // Top path, learned: 60 * 0.4 + 10 s learned signal + 60 * 0.4 + 4 s give-way + 100 s constant. Not the base 30 s signal.
        let l = eng.route(req("learned", true))
        XCTAssertEqual(l.route?.duration_s ?? 0, 162, accuracy: 0.01)
        XCTAssertEqual(l.meta.cost_model, "learned"); XCTAssertEqual(l.meta.intersection_costs, true)
        // Base with intersection costs: the bottom path (100 s) still wins over 120 s + 30 s signal + 4 s.
        XCTAssertEqual(eng.route(req(nil, true)).route?.duration_s ?? 0, 100, accuracy: 0.01)
    }

    // MARK: Durham graph

    static let durham = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../tests/regression/durham.graph").standardized.path

    /// The bidirectional, goal-directed, edge-based search against a plain one-directional Dijkstra over edges written here,
    /// with the same turn costs and via-node bans, on random node pairs. Pairs whose route touches a via-way restriction are
    /// skipped (both searches check those on the parent chain, which is label-order dependent).
    func testSearchMatchesIndependentEdgeBasedDijkstra() throws {
        let g = try Graph(path: Self.durham)
        var p = IntersectionParams()
        p.traffic_signals_s = 6; p.stop_s = 5; p.service_penalty_s = 15; p.urban_time_factor = ["residential": 1.2, "tertiary": 1.1]
        let T = IntersectionModel(g, p), costs = T.baseCosts(), w = costs.wt
        var viaNode = Set<UInt64>(), viaWayEdges = Set<Int>()
        for r in 0..<g.restrictionStats.total {
            let (seq, hgvOnly) = g.restriction(r)
            guard !hgvOnly else { continue }
            if seq.count == 2 { viaNode.insert(UInt64(seq[0]) << 32 | UInt64(seq[1])) } else { seq.forEach { viaWayEdges.insert(Int($0)) } }
        }
        func reference(_ s: Int, _ t: Int) -> (Int64, [Int])? {
            var dist = [Int64](repeating: .max, count: g.edgeCount), parent = [Int](repeating: -1, count: g.edgeCount)
            var heap = MinHeap()
            for k in g.outEdges(s) { dist[k] = Int64(w[k]); heap.push(Entry(key: dist[k], state: UInt32(k))) }
            while !heap.isEmpty {
                let top = heap.pop(), a = Int(top.state)
                if top.key > dist[a] { continue }
                if g.target(a) == t {
                    var path = [a], x = a
                    while parent[x] >= 0 { x = parent[x]; path.append(x) }
                    return (top.key, path.reversed())
                }
                for k in g.outEdges(g.target(a)) {
                    let tc = T.turnMs(a, k)
                    if tc < 0 || viaNode.contains(UInt64(a) << 32 | UInt64(k)) { continue }
                    let nd = top.key + tc + Int64(w[k])
                    if nd < dist[k] { dist[k] = nd; parent[k] = a; heap.push(Entry(key: nd, state: UInt32(k))) }
                }
            }
            return nil
        }
        let router = Router(graph: g)
        var o = SearchOptions(); o.turns = T; o.costs = costs
        var rng: UInt64 = 197, compared = 0, skipped = 0
        func next() -> Int { rng = rng &* 6364136223846793005 &+ 1442695040888963407; return Int(rng >> 33) % g.nodeCount }
        for _ in 0..<250 {
            let s = next(), t = next()
            guard s != t else { continue }
            let mine = router.route(from: s, to: t, o), ref = reference(s, t)
            XCTAssertEqual(mine == nil, ref == nil, "pair \(s) -> \(t)")
            guard let mine, let ref else { continue }
            if (mine.edges + ref.1).contains(where: viaWayEdges.contains) { skipped += 1; continue }
            XCTAssertEqual(mine.costMs, ref.0, "pair \(s) -> \(t)")
            XCTAssertEqual(mine.costMs, Int64(mine.edges.reduce(0) { $0 + Int(w[$1]) }) + T.pathTurns(mine.edges).reduce(0, +), "pair \(s) -> \(t): reported cost is the path's")
            compared += 1
        }
        XCTAssertGreaterThan(compared, 150, "skipped \(skipped)")
    }

    /// Every regression trip with intersection costs: maneuver times add up to the route time, alternatives included, and the
    /// answer is the same twice.
    func testDurationsAddUpOnDurhamTrips() throws {
        let eng = try Engine(graphPath: Self.durham)
        let trips = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: Self.durham).deletingLastPathComponent()
            .appendingPathComponent("trips.json"))) as! [[String: Any]]
        var checked = 0
        for t in trips.prefix(30) {
            var req = try JSONDecoder().decode(RouteRequest.self, from: JSONSerialization.data(withJSONObject: t["request"]!))
            req.options = req.options ?? RouteOptions(); req.options?.intersection_costs = true; req.options?.alternatives = 2
            let a = eng.route(req), b = eng.route(req)
            guard a.status == "ok", let routes = a.routes else { continue }
            XCTAssertEqual(a.route?.geometry.coordinates, b.route?.geometry.coordinates)
            for r in routes {
                XCTAssertEqual(r.maneuvers.reduce(0) { $0 + $1.duration_s }, r.duration_s, accuracy: 0.05 * Double(r.maneuvers.count) + 0.01)
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 15)
    }
}

extension RouteRequest {
    func withOptions(_ o: RouteOptions) -> RouteRequest { var r = self; r.options = o; return r }
}
