import Foundation
import XCTest
@testable import LowbridgeEngine

/// WW-7: graph cells (docs/interfaces/graph_cells.md v1). The Durham test graph was cut into 28 cells (tests/ww make_cell_fixture.py:
/// 22 local cells at zoom 13, 4 `mid` cells at zoom 11, 2 `hw` cells at zoom 10); the cells are stored uncompressed so these tests run on Linux.
final class CellTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    static let root = dir.appending(path: "Cells")
    static let durham = dir.appending(path: "../../../../../tests/regression/durham.graph").standardized.path
    static let whole = try! Engine(graphPath: durham)
    static let trips: [RouteRequest] = {
        let d = FileManager.default.contents(atPath: dir.appending(path: "../../../../../tests/regression/trips.json").standardized.path)!
        let rows = try! JSONSerialization.jsonObject(with: d) as! [[String: Any]]
        return rows.map { r in
            var q = try! JSONDecoder().decode(RouteRequest.self, from: JSONSerialization.data(withJSONObject: r["request"]!))
            q.departure_time = "2026-12-16T15:00:00Z"  // fixed: conditional restrictions do not move between runs
            return q
        }
    }()

    func store() throws -> CellStore { try CellStore(root: Self.root) }

    func cells(_ s: CellStore, levels: Set<String> = ["local"], limit: Int = .max) throws -> [CellFile] {
        var out: [CellFile] = []
        for r in s.index.allRows.sorted(by: { $0.key < $1.key }) where levels.contains(r.level) && out.count < limit {
            out.append(try s.cell(r.level, r.x, r.y)!)
        }
        return out
    }

    /// Duration, distance, geometry and every maneuver (the edge ids differ between graphs).
    func same(_ a: RouteResponse, _ b: RouteResponse, _ what: String) {
        XCTAssertEqual(a.status, b.status, what)
        guard let x = a.route, let y = b.route else { XCTAssertEqual(a.error?.code, b.error?.code, what); return }
        XCTAssertEqual(x.duration_s, y.duration_s, accuracy: 1e-9, what)
        XCTAssertEqual(x.distance_m, y.distance_m, accuracy: 1e-9, what)
        XCTAssertEqual(x.geometry.coordinates, y.geometry.coordinates, what)
        XCTAssertEqual(x.maneuvers.map { "\($0.type)/\($0.modifier ?? "") \($0.instruction) \($0.distance_m) \($0.lane_guidance?.lanes.count ?? -1)" },
                       y.maneuvers.map { "\($0.type)/\($0.modifier ?? "") \($0.instruction) \($0.distance_m) \($0.lane_guidance?.lanes.count ?? -1)" }, what)
        XCTAssertEqual(x.warnings.map(\.code), y.warnings.map(\.code), what)
    }

    // MARK: container

    func testVarintDeltaArraysDecodeLikeThePythonBuilderWrote() throws {
        func hex(_ s: String) -> [UInt8] { stride(from: 0, to: s.count, by: 2).map { UInt8(s[s.index(s.startIndex, offsetBy: $0)..<s.index(s.startIndex, offsetBy: $0 + 2)], radix: 16)! } }
        let a = hex("c801db0180fd0a95fb15a8fe8a8010fdffffff1f"), b = hex("80fbc6d202ffc5b3f1051414e30ffb07")  // scripts/ww/cells_v1.py delta_encode
        var head = "{\"meta\":{\"level\":\"local\",\"zoom\":13,\"x\":1,\"y\":2,\"nodes\":0,\"edges\":0},\"arrays\":[[\"a\",\"<i8\",[6],0,\"dv\",\(a.count)],[\"b\",\"<i4\",[3,2],32,\"dv\",\(b.count)]]}"
        while (12 + head.utf8.count) % 16 != 0 { head += " " }
        var d = Data("LBCL".utf8)
        d.append(contentsOf: [1, 0, 0, 0]); d.append(contentsOf: withUnsafeBytes(of: UInt32(head.utf8.count).littleEndian) { Array($0) })
        d.append(Data(head.utf8)); d.append(contentsOf: a); d.append(Data(count: 32 - a.count)); d.append(contentsOf: b)
        let c = try CellFile(d)
        XCTAssertEqual(c.level, "local"); XCTAssertEqual(c.zoom, 13); XCTAssertEqual(c.x, 1)
        XCTAssertEqual(try c.array("a", as: Int64.self), [100, -10, 89910, -90005, 2147483647, -2147483648])
        XCTAssertEqual(try c.array("b", as: Int32.self), [355000000, -790000000, 355000010, -789999990, 354999000, -790000500])
        XCTAssertThrowsError(try c.array("missing", as: Int32.self))
    }

    func testReaderRejectsAnotherMajorAndGarbage() throws {
        let c = try cells(try store(), limit: 1)[0]
        var raw = try Data(contentsOf: Self.root.appending(path: "local/\(c.zoom)/\(c.x)/\(c.y).cell"))
        XCTAssertNoThrow(try CellFile(raw))
        raw[4] = 2
        XCTAssertThrowsError(try CellFile(raw)) { XCTAssertEqual($0 as? CellError, .unsupportedMajor(2)) }
        raw[4] = 1; raw[0] = 0x58
        XCTAssertThrowsError(try CellFile(raw)) { XCTAssertEqual($0 as? CellError, .notACell) }
        XCTAssertThrowsError(try CellFile(Data(raw.prefix(100))))
        raw[0] = 0x4C; raw[6] = 9  // a newer minor is read as is
        XCTAssertEqual(try CellFile(raw).minor, 9)
    }

    func testCellArraysMatchTheirHeader() throws {
        let s = try store()
        let c = try cells(s).max { $0.edgeCount < $1.edgeCount }!
        let first = try c.array("first_out", as: UInt32.self), ll = try c.array("n_latlon", as: Int32.self)
        XCTAssertEqual(first.count, c.nodeCount + 1); XCTAssertEqual(Int(first.last!), c.edgeCount)
        XCTAssertEqual(ll.count, 2 * c.nodeCount)
        for i in stride(from: 0, to: ll.count, by: 2) { XCTAssertTrue((350_000_000...365_000_000).contains(ll[i]) && (-800_000_000 ... -780_000_000).contains(ll[i + 1])) }
        XCTAssertEqual(try c.array("e_kord", as: UInt8.self).count, c.edgeCount)
    }

    #if canImport(Compression)
    func testXzDecode() throws {
        let xz = Data(base64Encoded: "/Td6WFoAAATm1rRGAgAhARYAAAB0L+Wj4AMfABpdADYby1SoSQp+4DuYHN1uxamAcl9ZjzKzC9AAAAAA5QNY1M82/roAATagBgAAACfwOkSxxGf7AgAAAAAEWVo=")!
        XCTAssertEqual(try xzDecode(xz), Data(String(repeating: "lowbridge cells ", count: 50).utf8))
        XCTAssertEqual(try CellStore.defaultDecode(xz).count, 800)
        XCTAssertThrowsError(try xzDecode(xz.prefix(40)))
    }
    #endif

    // MARK: join

    func testJoinOfEveryLocalCellIsTheWholeGraph() throws {
        let s = try store()
        let (g, st) = try CellJoin.join(try cells(s))
        let w = Self.whole.graph
        XCTAssertEqual(g.nodeCount, w.nodeCount); XCTAssertEqual(g.edgeCount, w.edgeCount)
        XCTAssertEqual(st.restrictions, w.restrictionStats.total)
        XCTAssertEqual(st.unknownRestrictions, 0); XCTAssertEqual(st.unresolvedRestrictions, 0); XCTAssertEqual(st.droppedBorder, 0)
        XCTAssertEqual(g.restrictionStats.conditional, w.restrictionStats.conditional)
        // every edge key of the whole graph is in the joined graph with the same weight
        var joined: [String: Int] = [:]
        for e in 0..<g.edgeCount { joined["\(g.wayId(e)) \(g.nodeOsmId(g.source(e))!) \(g.nodeOsmId(g.target(e))!) \(g.weightMs(e))", default: 0] += 1 }
        for e in 0..<w.edgeCount { joined["\(w.wayId(e)) \(w.nodeOsmId(w.source(e))!) \(w.nodeOsmId(w.target(e))!) \(w.weightMs(e))", default: 0] -= 1 }
        XCTAssertTrue(joined.values.allSatisfy { $0 == 0 })
        // two directions of a road piece share their shape in the joined graph too (twin() reads it)
        var twins = 0
        for e in 0..<g.edgeCount where g.twin(e) != nil { twins += 1 }
        var wtwins = 0
        for e in 0..<w.edgeCount where w.twin(e) != nil { wtwins += 1 }
        XCTAssertEqual(twins, wtwins)
    }

    func testRoutesOnTheJoinedGraphAreTheWholeGraphsRoutes() throws {
        let (g, _) = try CellJoin.join(try cells(try store()))
        let engine = Engine(graph: g)
        for (i, req) in Self.trips.enumerated() { same(Self.whole.route(req), engine.route(req), "trip \(i)") }
        XCTAssertGreaterThanOrEqual(Self.trips.count, 40)
    }

    func testHighwayLevelsAddNothingWhereLocalCellsAreLoaded() throws {
        let s = try store()
        let (g, st) = try CellJoin.join(try cells(s, levels: ["local", "mid", "hw"]))
        XCTAssertEqual(g.edgeCount, Self.whole.graph.edgeCount); XCTAssertEqual(g.nodeCount, Self.whole.graph.nodeCount)
        XCTAssertGreaterThan(st.skippedDuplicates, 0)
        XCTAssertEqual(st.restrictions, Self.whole.graph.restrictionStats.total)
    }

    func testAPartialJoinDropsBorderEdgesAndCountsUnknownRestrictions() throws {
        let s = try store()
        let all = try cells(s)
        let some = Array(all.prefix(all.count / 3))
        let (g, st) = try CellJoin.join(some)
        XCTAssertLessThan(g.edgeCount, Self.whole.graph.edgeCount)
        XCTAssertGreaterThan(st.droppedBorder, 0)
        XCTAssertLessThanOrEqual(st.restrictions + st.unknownRestrictions, Self.whole.graph.restrictionStats.total)
        XCTAssertEqual(st.unresolvedRestrictions, 0, "a restriction is either complete or unknown, never half found")
        // highway-level cells alone still make a graph (nodes with only highway edges)
        let (h, hs) = try CellJoin.join(try cells(s, levels: ["hw"]))
        XCTAssertGreaterThan(h.edgeCount, 0); XCTAssertEqual(hs.skippedDuplicates, 0)
    }

    // MARK: corridor loop

    func testCorridorLoopRoutesLikeTheWholeGraph() throws {
        let s = try store()
        var cfg = CorridorConfig(parsing: "mid,2,2")
        cfg.margin = 0.02
        let router = CellRouter(store: s, config: cfg)
        let total = s.index.allRows.filter { $0.level == "local" }.reduce(0) { $0 + $1.size }
        var smaller = 0
        for (i, req) in Self.trips.prefix(24).enumerated() {
            s.clearCache()
            let (resp, st) = try router.route(req)
            same(Self.whole.route(req), resp, "trip \(i)")
            XCTAssertGreaterThanOrEqual(st.iterations, 1); XCTAssertEqual(st.unresolvedRestrictions, 0)
            if st.fetchedBytes < total { smaller += 1 }
        }
        XCTAssertGreaterThan(smaller, 0, "a corridor can be smaller than the whole region (Durham is only a few cells wide at zoom 13)")
    }

    func testCorridorWithRingsAndFileFetcherCountsCompressedBytesOncePerCell() throws {
        let s = try store()
        let router = CellRouter(store: s, config: CorridorConfig(parsing: "hw,1,1"))
        let (resp, st) = try router.route(Self.trips[0])
        XCTAssertEqual(resp.status, "ok")
        XCTAssertEqual(st.fetchedFiles, s.loadedCells)
        let sizes = Dictionary(uniqueKeysWithValues: s.index.allRows.map { ($0.key, $0.size) })
        XCTAssertEqual(st.fetchedBytes, st.loaded.reduce(0) { $0 + sizes[$1]! })
        let (_, again) = try router.route(Self.trips[0])  // warm: the cache holds the cells
        XCTAssertEqual(again.fetchedBytes, 0)
    }

    // MARK: fetching during the search

    func testJoinReportsTheBorderEdgesThatLeadOutOfWhatIsLoaded() throws {
        let s = try store()
        let all = try cells(s)
        XCTAssertTrue(try CellJoin.join(all).stats.frontier.isEmpty, "nothing leads out of a complete set of cells")
        let some = Array(all.prefix(all.count / 3)), loaded = Set(some.map { CellTile($0.x, $0.y) })
        let (g, st) = try CellJoin.join(some)
        XCTAssertFalse(st.frontier.isEmpty)
        for f in st.frontier { XCTAssertFalse(loaded.contains(f.tile)); XCTAssertLessThan(Int(f.node), g.nodeCount) }
    }

    func testTheSearchReportsWhichNodesItPopped() throws {
        let w = Self.whole, req = Self.trips[0], n = w.graph.nodeCount
        let (resp, reached) = w.route(req, watching: (0..<UInt32(n)).map { $0 })
        same(w.route(req), resp, "watching changes nothing")
        let popped = reached.filter { $0 }.count
        XCTAssertGreaterThan(popped, 0); XCTAssertLessThanOrEqual(popped, n)
        XCTAssertNil(w.router.popped, "recording is off again after the request")
    }

    func testPopRuleRoutesLikeTheWholeGraphAndAsksForCellsInRounds() throws {
        final class Spy: CellFetcher {
            let files = FileCellFetcher(root: CellTests.root)
            var rounds: [[String]] = []
            func fetch(_ path: String) throws -> Data { try files.fetch(path) }
            func prefetch(_ paths: [String], cancel: CancelToken?) throws { rounds.append(paths) }
        }
        let spy = Spy(), s = try CellStore(fetcher: spy)
        var cfg = CorridorConfig(parsing: "mid,end2,pop")
        cfg.margin = 0.02
        let router = CellRouter(store: s, config: cfg)
        var multi = 0
        for (i, req) in Self.trips.prefix(24).enumerated() {
            s.clearCache(); spy.rounds = []
            let (resp, st) = try router.route(req)
            same(Self.whole.route(req), resp, "trip \(i)")
            XCTAssertEqual(spy.rounds.flatMap { $0 }.count, st.fetchedFiles, "every cell is announced once, before it is read")
            if spy.rounds.count > 1 { multi += 1 }
        }
        XCTAssertGreaterThan(multi, 0, "at least one trip fetched neighbours that its search reached")
    }

    func testACancelledRequestFetchesNothing() throws {
        let s = try store(), t = CancelToken()
        t.cancel()
        XCTAssertThrowsError(try CellRouter(store: s).route(Self.trips[0], cancel: t)) { XCTAssertEqual(($0 as? RouteError)?.code, "cancelled") }
        XCTAssertEqual(s.fetchedFiles, 0)
    }

    func testConfigSpelling() {
        XCTAssertEqual(CorridorConfig(parsing: "auto,end4,pop").description, "auto,end 4.0km,route search pops")
        XCTAssertEqual(CorridorConfig(parsing: "auto,end4,pop30").description, "auto,end 4.0km,route search pops within 30.0km")
    }
}

/// The committed table of the US set (app/Lowbridge/Lowbridge/MapAssets/cell-components.json) against places whose answer is known.
final class CellConnectivityTests: XCTestCase {
    static let table = try! CellConnectivity(json: Data(contentsOf: CellTests.dir.appending(path: "../../../../../app/Lowbridge/Lowbridge/MapAssets/cell-components.json").standardized))
    static func p(_ lat: Double, _ lon: Double) -> Coordinate { Coordinate(lat: lat, lon: lon) }
    let honolulu = p(21.3069, -157.8583), kailua = p(21.4022, -157.7394), hilo = p(19.7241, -155.0868), kona = p(19.6400, -155.9969)
    let kahului = p(20.8893, -156.4729), lihue = p(21.9811, -159.3711), anchorage = p(61.2181, -149.9003), fairbanks = p(64.8378, -147.7164)
    let seattle = p(47.6062, -122.3321), miami = p(25.7617, -80.1918), nome = p(64.5011, -165.4064)

    /// An index that says every tile the test asks about has a local cell, with the US set's counts.
    func index(_ points: [Coordinate], nodes: Int? = nil) throws -> CellIndex {
        let t = Self.table
        let cells: [[String: Any]] = points.map { c in
            let k = cellTile(lat: c.lat, lon: c.lon, zoom: t.zoom)
            return ["key": "local/10/\(k.x)/\(k.y)", "level": "local", "zoom": 10, "x": k.x, "y": k.y]
        }
        return try CellIndex(json: JSONSerialization.data(withJSONObject: ["format_major": 1, "graph": ["nodes": nodes ?? t.nodes, "edges": t.edges],
                                                                           "levels": ["local": ["zoom": 10]], "cells": cells]))
    }

    func testNoRoadBetweenIslandsOrToAlaska() throws {
        for (a, b) in [(honolulu, hilo), (kahului, hilo), (honolulu, lihue), (seattle, anchorage), (miami, honolulu), (anchorage, nome), (kona, kahului)] {
            XCTAssertFalse(Self.table.mayConnect(a, b, try index([a, b])))
            XCTAssertFalse(Self.table.mayConnect(b, a, try index([a, b])))
        }
    }

    func testRoadsWithinOneNetwork() throws {
        for (a, b) in [(honolulu, kailua), (hilo, kona), (anchorage, fairbanks), (seattle, miami)] { XCTAssertTrue(Self.table.mayConnect(a, b, try index([a, b]))) }
    }

    func testAnotherSetOrAPointWithNoCellIsNeverRefused() throws {
        XCTAssertTrue(Self.table.mayConnect(honolulu, hilo, try index([honolulu, hilo], nodes: 1)))
        XCTAssertTrue(Self.table.mayConnect(honolulu, hilo, try index([honolulu])))
    }

    func testTheRouterRefusesBeforeItFetchesACell() throws {
        final class OnlyIndex: CellFetcher {
            let json: Data
            var asked: [String] = []
            init(_ json: Data) { self.json = json }
            func fetch(_ path: String) throws -> Data {
                asked.append(path)
                guard path == "cells.json" else { throw CellError.io(path) }
                return json
            }
        }
        let t = Self.table
        let cells: [[String: Any]] = [honolulu, hilo].map { c in
            let k = cellTile(lat: c.lat, lon: c.lon, zoom: 10)
            return ["key": "local/10/\(k.x)/\(k.y)", "level": "local", "zoom": 10, "x": k.x, "y": k.y]
        }
        let f = OnlyIndex(try JSONSerialization.data(withJSONObject: ["format_major": 1, "graph": ["nodes": t.nodes, "edges": t.edges], "levels": ["local": ["zoom": 10]], "cells": cells]))
        let r = CellRouter(store: try CellStore(fetcher: f))
        r.connectivity = t
        XCTAssertThrowsError(try r.route(RouteRequest(origin: honolulu, destination: hilo))) { XCTAssertEqual(($0 as? RouteError)?.code, "no_road_connection") }
        XCTAssertEqual(f.asked, ["cells.json"])
    }
}
