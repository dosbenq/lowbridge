import Foundation
import XCTest
@testable import LowbridgeEngine

/// 3x3 grid of two-way named roads, ~100 m apart, 10 s per block. Node id = row * 3 + col.
func grid() -> Fixture {
    var f = Fixture()
    for r in 0..<3 { for c in 0..<3 { f.nodes.append((35.99 + Double(r) * 0.001, -78.90 + Double(c) * 0.001)) } }
    for r in 0..<3 { for c in 0..<2 { f.road(r * 3 + c, r * 3 + c + 1, 10_000, name: "Row \(r)") } }
    for c in 0..<3 { for r in 0..<2 { f.road(r * 3 + c, (r + 1) * 3 + c, 10_000, name: "Col \(c)") } }
    return f
}

func loadFx(_ f: Fixture, _ name: String = #function) throws -> Graph {
    let p = tmpPath(name); try f.write(p); return try Graph(path: p, verifyCRC: true)
}

/// Plain one-directional edge-based Dijkstra over the fixture with via-node bans.
func referenceCost(_ f: Fixture, _ s: Int, _ t: Int, bans: Bool) -> Int? {
    if s == t { return 0 }
    let E = f.edges
    let banned = Set(f.restrictions.filter { $0.count == 2 && bans }.map { "\($0[0]),\($0[1])" })
    var d = [Int](repeating: .max, count: E.count), done = Set<Int>()
    for (i, e) in E.enumerated() where e.u == s { d[i] = min(d[i], Int(e.w)) }
    while let e = d.indices.filter({ !done.contains($0) && d[$0] != .max }).min(by: { d[$0] < d[$1] }) {
        done.insert(e)
        if E[e].v == t { return d[e] }
        for k in E.indices where E[k].u == E[e].v && !banned.contains("\(e),\(k)") {
            d[k] = min(d[k], d[e] + Int(E[k].w))
        }
    }
    return nil
}

final class GraphTests: XCTestCase {
    func testSpecExampleEdgeBytes() throws {
        // EDGES[1000] from the byte-by-byte example in docs/interfaces/graph.md.
        let hex = "F5010000 EA3E0000 08070000 10270000 07000000 2A000000 0300 8005 03 28 0000"
        var raw = Data()
        let h = Array(hex.replacingOccurrences(of: " ", with: ""))
        for i in stride(from: 0, to: h.count, by: 2) { raw.append(UInt8(String(h[i...i + 1]), radix: 16)!) }
        var f = Fixture()
        f.nodes = Array(repeating: (36, -79), count: 502)
        f.edge(0, 501, 1)
        f.rawEdges = raw
        let g = try loadFx(f)
        XCTAssertEqual(g.target(0), 501)
        XCTAssertEqual(g.weightMs(0), 16106)
        XCTAssertEqual(g.lengthM(0), 180)
        XCTAssertEqual(g.flags(0), 0x0580)
        XCTAssertEqual(g.roadClass(0), 3)
    }

    func testRejectsBadFiles() throws {
        var f = grid(); f.magic = "LBG1"
        XCTAssertThrowsError(try loadFx(f)) { XCTAssertEqual($0 as? GraphError, .badMagic) }
        f = grid(); f.major = 2
        XCTAssertThrowsError(try loadFx(f)) { XCTAssertEqual($0 as? GraphError, .badVersion(2)) }
        f = grid(); f.dropSection = 13
        XCTAssertThrowsError(try loadFx(f)) { XCTAssertEqual($0 as? GraphError, .missingSection(13)) }
        f = grid(); f.corruptCRC = true
        XCTAssertThrowsError(try loadFx(f))
        let p = tmpPath("trunc"); try grid().write(p)
        let d = try Data(contentsOf: URL(fileURLWithPath: p)); try d.dropLast(16).write(to: URL(fileURLWithPath: p))
        XCTAssertThrowsError(try Graph(path: p)) { XCTAssertEqual($0 as? GraphError, .truncated) }
    }

    func testLoadsGridAndReversedShape() throws {
        var f = grid()
        f.road(0, 8, 99_000, name: "Diagonal", shape: [(35.9905, -78.8995), (35.9915, -78.8985)])
        let g = try loadFx(f)
        XCTAssertEqual(g.nodeCount, 9); XCTAssertEqual(g.edgeCount, 26)
        XCTAssertEqual(g.metadata["region"] as? String, "test")
        let ids = f.ids, fwd = ids[24], back = ids[25]
        XCTAssertEqual(g.shape(fwd).map { ($0.lat * 1e6).rounded() / 1e6 }, [35.99, 35.9905, 35.9915, 35.992])
        XCTAssertEqual(g.shape(back).map { ($0.lat * 1e6).rounded() / 1e6 }, [35.992, 35.9915, 35.9905, 35.99])
        XCTAssertEqual(g.twin(fwd), back)
        XCTAssertEqual(g.label(fwd).name, "Diagonal")
    }
}

final class SearchTests: XCTestCase {
    func testOneWay() throws {
        var f = Fixture()
        f.nodes = Array(repeating: (36, -79), count: 3)
        f.edge(0, 1, 100)                         // one-way 0 -> 1
        f.edge(1, 2, 100); f.edge(2, 0, 100)      // way back around
        let r = Router(graph: try loadFx(f))
        XCTAssertEqual(r.route(from: 0, to: 1)?.costMs, 100)
        XCTAssertEqual(r.route(from: 1, to: 0)?.costMs, 200)
        XCTAssertEqual(r.route(from: 1, to: 1)?.costMs, 0)
    }

    /// #102: costs past Int32.max (596 h), as a long penalised trip on a multi-region graph can reach, must not wrap.
    func testCostsPastInt32() throws {
        var f = Fixture()
        f.nodes = Array(repeating: (36, -79), count: 5)
        let big: UInt32 = 1_500_000_000  // 417 h per edge
        f.edge(0, 1, big); f.edge(1, 2, big); f.edge(2, 3, big)  // 4.5e9 ms along the chain
        f.edge(0, 4, 2_000_000_000); f.edge(4, 3, 2_000_000_000)  // 4.0e9 ms: the true best, and each leg is near Int32.max
        let r = Router(graph: try loadFx(f))
        XCTAssertGreaterThan(4_000_000_000, Int64(Int32.max))
        let res = r.route(from: 0, to: 3)
        XCTAssertEqual(res?.costMs, 4_000_000_000)
        XCTAssertEqual(res?.edges.count, 2)
        XCTAssertNil(r.route(from: 3, to: 0))
        // Seed costs (start-heading penalty) add on top of a path already beyond Int32.max.
        let seeded = r.search(fwd: [(0, NONE, uTurnPenaltyMs)], bwd: [(3, NONE, 0)], SearchOptions())
        XCTAssertEqual(seeded?.costMs, 4_000_000_000 + uTurnPenaltyMs)
    }

    func testNoRoute() throws {
        var f = Fixture()
        f.nodes = Array(repeating: (36, -79), count: 4)
        f.road(0, 1, 10); f.road(2, 3, 10)
        XCTAssertNil(Router(graph: try loadFx(f)).route(from: 0, to: 3))
    }

    func testTurnRestrictionForcesDetour() throws {
        var f = grid()
        f.edges[12].w = 15_000  // 0->3 slower, so 0->1->4 is the unique best way to node 4
        // No left turn from Row 0 eastbound (0->1) onto Col 1 northbound (1->4).
        f.restrictions = [[0, 16]]
        XCTAssertEqual(f.edges[0].v, 1); XCTAssertEqual(f.edges[16].u, 1); XCTAssertEqual(f.edges[16].v, 4)
        let g = try loadFx(f), r = Router(graph: g)
        var o = SearchOptions(); o.turnRestrictions = false
        XCTAssertEqual(r.route(from: 0, to: 4, o)?.edges.map { g.target($0) }, [1, 4])
        XCTAssertEqual(r.route(from: 0, to: 4)?.costMs, 25_000)
        XCTAssertEqual(r.route(from: 0, to: 4)?.edges.map { g.target($0) }, [3, 4])
        XCTAssertEqual(r.route(from: 0, to: 7, o)?.costMs, 30_000)
        XCTAssertEqual(r.route(from: 0, to: 7)?.costMs, 35_000)
        XCTAssertEqual(r.route(from: 1, to: 4)?.costMs, 10_000)  // the turn itself is fine from elsewhere
        // hgv-only bans do not apply to cars.
        f.hgvOnly = [0]
        XCTAssertEqual(Router(graph: try loadFx(f)).route(from: 0, to: 4)?.costMs, 20_000)
    }

    func testViaWayRestriction() throws {
        var f = grid()
        f.edges[12].w = 15_000
        // Ban 0->1->4->7 (via way 1->4) but not its parts.
        f.restrictions = [[0, 16, 18]]
        XCTAssertEqual(f.edges[18].u, 4); XCTAssertEqual(f.edges[18].v, 7)
        let g = try loadFx(f), r = Router(graph: g)
        XCTAssertEqual(r.route(from: 0, to: 7)?.costMs, 35_000)
        XCTAssertEqual(r.route(from: 0, to: 4)?.costMs, 20_000)
        XCTAssertEqual(r.route(from: 1, to: 7)?.costMs, 20_000)
        // Every meeting point of the two searches must respect it too.
        for s in 0..<9 { for t in 0..<9 {
            let p = r.route(from: s, to: t)!.edges
            XCTAssertFalse(zip(zip(p, p.dropFirst()), p.dropFirst(2)).contains { $0.0 == f.ids[0] && $0.1 == f.ids[16] && $1 == f.ids[18] })
        } }
    }

    func testRandomAgainstReference() throws {
        var rng = SystemRandomNumberGenerator()
        for round in 0..<60 {
            var f = Fixture()
            let n = 12
            f.nodes = Array(repeating: (36, -79), count: n)
            for _ in 0..<30 { let u = Int.random(in: 0..<n, using: &rng), v = Int.random(in: 0..<n, using: &rng)
                if u != v { f.edge(u, v, UInt32.random(in: 1...1000, using: &rng)) } }
            let E = f.edges
            if round % 3 >= 1 {  // via-node bans
                for a in E.indices { for b in E.indices where E[b].u == E[a].v && Int.random(in: 0..<5, using: &rng) == 0 { f.restrictions.append([a, b]) } }
            }
            if round % 3 == 2 {  // plus via-way bans: legality only (labels make these approximate)
                for a in E.indices { for b in E.indices where E[b].u == E[a].v { for c in E.indices where E[c].u == E[b].v && Int.random(in: 0..<4, using: &rng) == 0 {
                    f.restrictions.append([a, b, c]) } } }
            }
            let g = try loadFx(f, "rand\(round)"), r = Router(graph: g)
            let ids = f.ids
            let bans: [[Int]] = f.restrictions.map { $0.map { ids[$0] } }
            for s in 0..<n { for t in 0..<n {
                let res = r.route(from: s, to: t)
                if round % 3 < 2 {
                    XCTAssertEqual(res.map { Int($0.costMs) }, referenceCost(f, s, t, bans: true), "round \(round) \(s)->\(t)")
                }
                guard let p = res?.edges, s != t else { continue }
                XCTAssertEqual(g.source(p.first!), s); XCTAssertEqual(g.target(p.last!), t)
                let total: Int = p.map { Int(g.weightMs($0)) }.reduce(0, +)
                XCTAssertEqual(total, Int(res!.costMs))
                for (x, y) in zip(p, p.dropFirst()) { XCTAssertEqual(g.target(x), g.source(y)) }
                for ban in bans where p.count >= ban.count {
                    let seq: [Int] = ban
                    let hit = (0...(p.count - seq.count)).contains { (i: Int) -> Bool in Array(p[i..<(i + seq.count)]) == seq }
                    XCTAssertFalse(hit, "round \(round) \(s)->\(t) uses banned \(ban)")
                }
            } }
        }
    }
}

final class EngineTests: XCTestCase {
    func engine(_ f: Fixture = grid()) throws -> Engine {
        let p = tmpPath("engine"); try f.write(p); return try Engine(graphPath: p)
    }

    func testRouteResponse() throws {
        var f = grid(); f.bbox = [-79, 35, -78, 37]
        f.edges[16].w = 30_000; f.edges[17].w = 30_000  // slow Col 1 between rows 0 and 1: unique best route
        let e = try engine(f)
        // From mid Row 0 (between nodes 0 and 1) to mid Col 2 (between nodes 5 and 8).
        var req = RouteRequest(origin: Coordinate(lat: 35.99001, lon: -78.8995), destination: Coordinate(lat: 35.9915, lon: -78.89801))
        req.options = RouteOptions(intersection_costs: false)  // exact speed-limit times (#198)
        let resp = e.route(req)
        XCTAssertEqual(resp.status, "ok", "\(String(describing: resp.error))")
        let rt = try XCTUnwrap(resp.route)
        XCTAssertEqual(rt.duration_s, 30, accuracy: 0.01)  // half, full, full, half block
        XCTAssertEqual(rt.snapped_origin.lat, 35.99, accuracy: 1e-6)
        XCTAssertEqual(rt.geometry.coordinates.first!, [-78.8995, 35.99])
        XCTAssertEqual(rt.geometry.coordinates.last!, [-78.898, 35.9915])
        XCTAssertEqual(rt.maneuvers.first?.type, "depart")
        XCTAssertEqual(rt.maneuvers.last?.type, "arrive")
        XCTAssertEqual(rt.maneuvers.first?.street_name, "Row 0")
        let turn = try XCTUnwrap(rt.maneuvers.first { $0.type == "turn" })
        XCTAssertEqual(turn.modifier, "left"); XCTAssertEqual(turn.street_name, "Col 2")
        XCTAssertEqual(turn.instruction, "Turn left onto Col 2")
        XCTAssertEqual(rt.maneuvers.map(\.duration_s).reduce(0, +), 30, accuracy: 0.2)
        // Same edge, backwards along it (uses the twin).
        req.destination = Coordinate(lat: 35.99, lon: -78.8998)
        XCTAssertEqual(e.route(req).route?.duration_s ?? -1, 3, accuracy: 0.01)
        // JSON round trip.
        let js = e.route(json: try JSONEncoder().encode(req))
        XCTAssertEqual(try JSONDecoder().decode(RouteResponse.self, from: js).status, "ok")
    }

    func testSnapOnJunctionIsNotForcedOntoOneWay() throws {
        var f = Fixture()
        f.nodes = [(35.99, -78.90), (35.99, -78.899), (35.991, -78.899)]
        f.edge(0, 1, 7_000, name: "One Way")   // A -> B only; listed first, so it wins the snap tie at B
        f.road(1, 2, 9_000, name: "Two Way")
        let e = try engine(f)
        let r = e.route(RouteRequest(origin: Coordinate(lat: 35.991, lon: -78.899), destination: Coordinate(lat: 35.99, lon: -78.899)))
        XCTAssertEqual(r.route?.duration_s ?? -1, 9, accuracy: 0.01, "\(String(describing: r.error))")
        let same = e.route(RouteRequest(origin: Coordinate(lat: 35.99, lon: -78.899), destination: Coordinate(lat: 35.99, lon: -78.899)))
        XCTAssertEqual(same.route?.duration_s, 0)
    }

    func testAvoidTollsAndLongSegmentSnap() throws {
        var f = Fixture()
        // A 5 km straight road with no shape points, and a toll shortcut next to a slow road.
        f.nodes = [(35.90, -78.90), (35.945, -78.90), (35.90, -78.899), (35.945, -78.899)]
        f.road(0, 1, 300_000, name: "Long Road")
        f.edge(2, 3, 100_000, name: "Toll Road", flags: EdgeFlag.toll)
        f.road(2, 0, 1_000); f.road(3, 1, 1_000)
        let e = try engine(f)
        var req = RouteRequest(origin: Coordinate(lat: 35.90, lon: -78.899), destination: Coordinate(lat: 35.945, lon: -78.899))
        XCTAssertEqual(e.route(req).route?.duration_s ?? -1, 100, accuracy: 0.01)
        req.options = RouteOptions(avoid_tolls: true)
        XCTAssertEqual(e.route(req).route?.duration_s ?? -1, 302, accuracy: 0.01)
        // Mid-way along the long road, ~2.5 km from any point of it.
        let mid = e.route(RouteRequest(origin: Coordinate(lat: 35.9225, lon: -78.9001), destination: Coordinate(lat: 35.945, lon: -78.90)))
        XCTAssertEqual(mid.route?.duration_s ?? -1, 150, accuracy: 0.5, "\(String(describing: mid.error))")
    }

    func testErrors() throws {
        var f = grid(); f.bbox = [-79, 35, -78, 37]
        f.nodes += [(35.5, -78.5), (35.5001, -78.5)]; f.road(9, 10, 10)
        let e = try engine(f)
        let o = Coordinate(lat: 35.99, lon: -78.8995)
        func code(_ d: Coordinate, _ edit: (inout RouteRequest) -> Void = { _ in }) -> String? {
            var r = RouteRequest(origin: o, destination: d); edit(&r); return e.route(r).error?.code
        }
        XCTAssertEqual(code(Coordinate(lat: 95, lon: 0)), "invalid_request")
        XCTAssertEqual(code(Coordinate(lat: 40, lon: -78.9)), "out_of_region")
        XCTAssertEqual(code(Coordinate(lat: 36.5, lon: -78.9)), "no_road_nearby")
        XCTAssertEqual(code(Coordinate(lat: 35.5, lon: -78.5)), "no_route")
        XCTAssertEqual(code(o) { $0.options = RouteOptions(cost_model: "traffic") }, "unsupported_option")
        XCTAssertEqual(code(o) { $0.departure_time = "tomorrow" }, "invalid_request")
        XCTAssertNil(code(o) { $0.departure_time = "2026-12-15T07:30:00-05:00" })
        let bad = e.route(json: Data("{\"origin\":1}".utf8))
        XCTAssertEqual(try JSONDecoder().decode(RouteResponse.self, from: bad).error?.code, "invalid_request")
    }
}
