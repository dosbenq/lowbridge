import Foundation
import XCTest
@testable import LowbridgeEngine

/// Writes a synthetic "Traffic flow" vector tile (no real TomTom data is committed): one line feature per piece, with
/// relative_speed, openlr and optionally road_closure.
enum FakeFlowTile {
    static func varint(_ v: UInt64) -> [UInt8] { var v = v, o: [UInt8] = []; repeat { var b = UInt8(v & 0x7F); v >>= 7; if v > 0 { b |= 0x80 }; o.append(b) } while v > 0; return o }
    static func key(_ f: Int, _ w: Int) -> [UInt8] { varint(UInt64(f << 3 | w)) }
    static func bytes(_ f: Int, _ b: [UInt8]) -> [UInt8] { key(f, 2) + varint(UInt64(b.count)) + b }
    static func zz(_ v: Int) -> UInt64 { UInt64(bitPattern: Int64((v << 1) ^ (v >> 63))) }

    /// pieces: polyline (lat, lon), relative speed, closed.
    static func make(_ tile: TileID, _ pieces: [(pts: [(lat: Double, lon: Double)], rel: Double, closed: Bool)], extent: Int = 4096) -> Data {
        let n = Double(1 << tile.z)
        func px(_ p: (lat: Double, lon: Double)) -> (Int, Int) {
            let la = p.lat * .pi / 180
            let x = ((p.lon + 180) / 360 * n - Double(tile.x)) * Double(extent)
            let y = ((1 - asinh(tan(la)) / .pi) / 2 * n - Double(tile.y)) * Double(extent)
            return (Int(x.rounded()), Int(y.rounded()))
        }
        let keys = ["relative_speed", "openlr", "road_closure", "road_category"]
        var values: [[UInt8]] = [], feats: [[UInt8]] = []
        for (i, p) in pieces.enumerated() {
            var rel = p.rel.bitPattern.littleEndian
            let relV = withUnsafeBytes(of: &rel) { Array($0) }
            values.append(key(3, 1) + relV)                              // double
            values.append(bytes(1, Array("openlr-\(i)".utf8)))           // string
            values.append(key(7, 0) + varint(1))                         // bool true
            values.append(bytes(1, Array("street".utf8)))
            let b = values.count - 4
            var tags: [UInt64] = [0, UInt64(b), 1, UInt64(b + 1), 3, UInt64(b + 3)]
            if p.closed { tags += [2, UInt64(b + 2)] }
            var geom: [UInt64] = [], cx = 0, cy = 0
            let q = p.pts.map(px)
            geom.append(UInt64(1 | 1 << 3)); geom += [zz(q[0].0 - cx), zz(q[0].1 - cy)]; cx = q[0].0; cy = q[0].1
            geom.append(UInt64(2 | (q.count - 1) << 3))
            for r in q.dropFirst() { geom += [zz(r.0 - cx), zz(r.1 - cy)]; cx = r.0; cy = r.1 }
            feats.append(bytes(2, tags.flatMap(varint)) + key(3, 0) + varint(2) + bytes(4, geom.flatMap(varint)))
        }
        var layer = key(15, 0) + varint(2) + bytes(1, Array("Traffic flow".utf8))
        for f in feats { layer += bytes(2, f) }
        for k in keys { layer += bytes(3, Array(k.utf8)) }
        for v in values { layer += bytes(4, v) }
        layer += key(5, 0) + varint(UInt64(extent))
        return Data(bytes(3, layer))
    }
}

final class TrafficTests: XCTestCase {
    static let durham = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../tests/regression/durham.graph").standardized.path
    static let engine: Engine = { let e = try! Engine(graphPath: durham, intersectionParams: .lb197); e.prepare(); return e }()

    /// A city trip across Durham (regression trip "car guess_rd to fayetteville").
    func request(_ opts: RouteOptions? = RouteOptions(intersection_costs: true)) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 36.0255, lon: -78.9105), destination: Coordinate(lat: 35.9785, lon: -78.8985))
        r.options = opts
        return r
    }

    /// The flow pieces a feed would send for the route's edges (each edge its own piece), at `rel` of free flow.
    func tiles(for route: Route, rel: Double, closed: Set<Int> = [], every: Int = 1) -> [(TileID, Data)] {
        let g = Self.engine.graph
        var byTile: [TileID: [(pts: [(lat: Double, lon: Double)], rel: Double, closed: Bool)]] = [:]
        for (i, e) in route.edge_ids!.enumerated() where i % every == 0 {
            let pts = g.shape(e)
            let t = TileID.containing(lat: pts[0].lat, lon: pts[0].lon, z: 12)
            byTile[t, default: []].append((pts, rel, closed.contains(e)))
        }
        return byTile.keys.sorted().map { ($0, FakeFlowTile.make($0, byTile[$0]!)) }
    }

    func encoded(_ r: RouteResponse) -> Data {
        var r = r; r.meta.compute_ms = 0
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        return try! enc.encode(r)
    }

    func testDecodesTheFlowTileItWrote() throws {
        let t = TileID.containing(lat: 36.0, lon: -78.9, z: 12)
        let pts: [(lat: Double, lon: Double)] = [(36.0, -78.9), (36.001, -78.899), (36.002, -78.899)]
        let ps = try MVT.flowPieces(FakeFlowTile.make(t, [(pts, 0.4, false), (pts.reversed(), 1, true)]), tile: t)
        XCTAssertEqual(ps.count, 2)
        XCTAssertEqual(ps[0].relativeSpeed!, 0.4, accuracy: 1e-9)
        XCTAssertFalse(ps[0].closed); XCTAssertTrue(ps[1].closed)
        XCTAssertEqual(ps[0].openlr, "openlr-0"); XCTAssertEqual(ps[0].roadCategory, "street")
        for (a, b) in zip(ps[0].points, pts) { XCTAssertEqual(a.lat, b.lat, accuracy: 2e-5); XCTAssertEqual(a.lon, b.lon, accuracy: 2e-5) }
        XCTAssertThrowsError(try MVT.flowPieces(Data([0x1A, 0xFF]), tile: t))  // truncated
    }

    func testOverlaySlowsTheRouteAndKeepsTypicalManeuvers() throws {
        let e = Self.engine
        let base = e.route(request())
        let r0 = try XCTUnwrap(base.route)
        XCTAssertNil(r0.traffic); XCTAssertNil(base.meta.traffic)
        let (o, st) = e.trafficOverlay(tiles: tiles(for: r0, rel: 0.8), age_s: 60)
        XCTAssertGreaterThan(st.matchRate, 0.95)
        XCTAssertGreaterThan(st.edges, r0.edge_ids!.count / 2)
        XCTAssertTrue(o.edges.allSatisfy { $0[1] == 80 })
        var req = request(); req.traffic = o
        let live = e.route(req)
        let r1 = try XCTUnwrap(live.route), tr = try XCTUnwrap(r1.traffic)
        XCTAssertEqual(live.meta.traffic, "live")
        // 80% of free flow on most of the route: slower (a little less than 1.25x: junction delays are not scaled), and the
        // delay explains the whole difference.
        XCTAssertGreaterThan(r1.duration_s, r0.duration_s * 1.1)
        XCTAssertEqual(tr.typical_s + tr.delay_s, r1.duration_s, accuracy: 0.01)
        XCTAssertEqual(tr.profile.first!, [0, 0]); XCTAssertEqual(tr.profile.last![1], tr.delay_s, accuracy: 0.001)
        XCTAssertGreaterThan(tr.covered_m, r1.distance_m * 0.3)
        XCTAssertEqual(tr.source, "TomTom")
        if r1.edge_ids == r0.edge_ids {  // same route: typical time and maneuvers are exactly the untrafficked ones
            XCTAssertEqual(tr.typical_s, r0.duration_s, accuracy: 0.01)
            XCTAssertEqual(r1.maneuvers.map(\.duration_s), r0.maneuvers.map(\.duration_s))
        }
        // The ETA at the start is typical + delay once: the maneuvers alone add up to the typical time.
        XCTAssertLessThan(r1.maneuvers.reduce(0) { $0 + $1.duration_s }, tr.typical_s + 1)
    }

    /// Typical times already hold the usual slowdown of the hour (NAV-3): a live speed close to that must not be charged on top of it.
    func testLiveSpeedsAreMeasuredFromFreeFlowNotFromTypical() throws {
        let e = try Engine(graphPath: IntersectionCostTests.durham)
        var q = request(); q.departure_time = "2027-01-13T16:30:00-05:00"
        let typical = try XCTUnwrap(e.route(q).route), all = Array(0..<e.graph.edgeCount)
        func live(_ pct: Int, age: Double = 0) throws -> Double {
            q.traffic = TrafficOverlay(edges: all.map { [$0, pct] }, age_s: age)
            return try XCTUnwrap(e.route(q).route).duration_s
        }
        XCTAssertEqual(try live(95), typical.duration_s, accuracy: 0.01)  // the evening peak is slower than this already
        let jam = try live(40)
        XCTAssertGreaterThan(jam, typical.duration_s * 1.3)
        XCTAssertLessThan(jam, typical.duration_s * 2.5)  // 2.5 times free flow, not 2.5 times the peak
        let old = try live(40, age: 1200)  // half faded: between the two
        XCTAssertGreaterThan(old, typical.duration_s); XCTAssertLessThan(old, jam)
    }

    func testSameInputsSameAnswerAndNoLeftoverState() throws {
        let e = Self.engine
        var opts = RouteOptions(avoid_highways: true, intersection_costs: true); opts.alternatives = 2
        let r0 = try XCTUnwrap(e.route(request(opts)).route)
        let (a, _) = e.trafficOverlay(tiles: tiles(for: r0, rel: 0.3), age_s: 0)
        let (b, _) = e.trafficOverlay(tiles: tiles(for: r0, rel: 0.8, every: 2), age_s: 900)
        var ra = request(opts); ra.traffic = a
        var rb = request(opts); rb.traffic = b
        let first = encoded(e.route(ra)); _ = e.route(rb); _ = e.route(request(opts))
        XCTAssertEqual(encoded(e.route(ra)), first)
        // Without an overlay the answer is what it was before any overlay was used.
        let plain = encoded(e.route(request(opts)))
        XCTAssertEqual(encoded(e.route(request(opts))), plain)
        for o in [RouteOptions(), RouteOptions(intersection_costs: true), RouteOptions(avoid_highways: true)] {
            let before = encoded(Engine(copying: e).route(request(o)))
            XCTAssertEqual(encoded(e.route(request(o))), before)
        }
    }

    func testClosureIsAvoidedEvenForAVehicleAndWarnedWhenUnavoidable() throws {
        let e = Self.engine, g = e.graph
        let r0 = try XCTUnwrap(e.route(request()).route)
        let ids = r0.edge_ids!
        let mid = ids[ids.count / 2]
        let closed: [Int] = [mid] + (g.twin(mid).map { [$0] } ?? [])
        let o = TrafficOverlay(edges: [], closed: closed, age_s: 0)
        for veh in [nil, Vehicle(height_m: 3, weight_kg: 7000, hgv: true)] {
            var q = request(); q.traffic = o; q.vehicle = veh
            let r = try XCTUnwrap(e.route(q).route)
            XCTAssertFalse(r.edge_ids!.contains(mid), "vehicle \(veh == nil ? "none" : "truck")")
            XCTAssertEqual(r.traffic?.closed_edges, 0)
            XCTAssertFalse(r.warnings.contains { $0.code == "traffic_closure" })
        }
        // Starting on a closed road still works: the route uses it and says so; the penalty is not in duration_s.
        let first = ids[0]
        var q = request(); q.traffic = TrafficOverlay(edges: [], closed: [first] + (g.twin(first).map { [$0] } ?? [Int]()), age_s: 0)
        let r = try XCTUnwrap(e.route(q).route)
        XCTAssertLessThan(r.duration_s, 3600)
        if r.edge_ids!.contains(first) { XCTAssertTrue(r.warnings.contains { $0.code == "traffic_closure" }) }
    }

    func testStaleForeignOrFutureOverlaysAreIgnored() throws {
        let e = Self.engine
        let plain = try XCTUnwrap(e.route(request()).route)
        let slow = TrafficOverlay(edges: plain.edge_ids!.map { [$0, 20] }, age_s: 0, observed_at: "2026-12-15T08:00:00-05:00")
        var cases: [(TrafficOverlay, String?, String, String)] = []
        var o = slow; o.age_s = 1801; cases.append((o, nil, "stale", "traffic_stale"))
        o = slow; o.graph_built_at = "1999-01-01T00:00:00Z"; cases.append((o, nil, "ignored", "traffic_ignored"))
        o = slow; o.age_s = -1; cases.append((o, nil, "ignored", "traffic_ignored"))
        cases.append((slow, "2026-12-15T09:30:00-05:00", "ignored", "traffic_ignored"))
        for (ov, dep, status, code) in cases {
            var q = request(); q.traffic = ov; q.departure_time = dep
            var p = request(); p.departure_time = dep
            let resp = e.route(q), r = try XCTUnwrap(resp.route), ref = try XCTUnwrap(e.route(p).route)
            XCTAssertEqual(resp.meta.traffic, status)
            XCTAssertEqual(r.duration_s, ref.duration_s); XCTAssertEqual(r.edge_ids, ref.edge_ids)
            XCTAssertTrue(r.warnings.contains { $0.code == code }); XCTAssertNil(r.traffic)
        }
        // Within the hour, and at 20 min old (half faded), it applies.
        var q = request(); q.traffic = slow; q.traffic!.age_s = 1200; q.departure_time = "2026-12-15T08:30:00-05:00"
        let half = try XCTUnwrap(e.route(q).route)
        q.traffic!.age_s = 0
        let full = try XCTUnwrap(e.route(q).route)
        XCTAssertGreaterThan(half.duration_s, plain.duration_s * 1.1)
        XCTAssertLessThan(half.duration_s, full.duration_s)
        XCTAssertEqual(Engine.trafficFreshness(age_s: 600), 1); XCTAssertEqual(Engine.trafficFreshness(age_s: 1200), 0.5, accuracy: 1e-9)
        XCTAssertEqual(Engine.trafficFreshness(age_s: 1800), 0)
    }

    func testTrafficCanChangeTheRoute() throws {
        let e = Self.engine
        let r0 = try XCTUnwrap(e.route(request()).route)
        // Crawling (5% of free flow) on every edge of the typical route: another way is faster.
        var q = request(); q.traffic = TrafficOverlay(edges: r0.edge_ids!.map { [$0, 5] }, age_s: 0)
        let r1 = try XCTUnwrap(e.route(q).route)
        XCTAssertNotEqual(r1.edge_ids, r0.edge_ids)
        XCTAssertLessThan(r1.duration_s, r0.duration_s * 20)
    }

    func testCorridorTilesFollowTheFirstMinutes() throws {
        let r = try XCTUnwrap(Self.engine.route(request()).route)
        let start = r.geometry.coordinates[0]
        let all = Engine.corridorTiles(route: r, horizon_s: 1e9, margin_m: 0)
        let first = Engine.corridorTiles(route: r, horizon_s: 0, margin_m: 0)
        XCTAssertTrue(first.contains(.containing(lat: start[1], lon: start[0], z: 12)))
        XCTAssertLessThanOrEqual(first.count, all.count)
        XCTAssertGreaterThanOrEqual(Engine.corridorTiles(route: r, horizon_s: 1e9, margin_m: 1000).count, all.count)
        let b = TileID(z: 12, x: 1149, y: 1606).bounds
        XCTAssertLessThan(b.s, b.n); XCTAssertLessThan(b.w, b.e)
    }
}

extension Engine {
    /// A fresh engine on the same graph file (tests: answers from an engine that never saw an overlay).
    convenience init(copying e: Engine) { try! self.init(graphPath: TrafficTests.durham, intersectionParams: e.intersectionParams) }
}
