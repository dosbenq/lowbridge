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

    func testHighwayCellsAlongACorridorRouteLikeTheBox() throws {
        let s = try store()
        let box = CellRouter(store: s, config: CorridorConfig(parsing: "hw,end2,pop"))
        var narrow = CorridorConfig(parsing: "hw,end2,pop,hwcor1")
        narrow.hwBoxSmall = 0  // the fixture's boxes are small
        let cor = CellRouter(store: s, config: narrow)
        for (i, req) in Self.trips.prefix(12).enumerated() {
            let a = try box.route(req), b = try cor.route(req)
            same(a.response, b.response, "trip \(i)")
            XCTAssertLessThanOrEqual(b.stats.hwCells, a.stats.hwCells, "trip \(i)")
        }
        XCTAssertEqual(CorridorConfig(parsing: "auto,end4,pop30,hwcor40").description, "auto,end 4.0km,route search pops within 30.0km,hw within 40.0km")
    }

    func testARouteThatStillNeedsCellsAfterTheLastRoundIsNotReturned() throws {
        var cfg = CorridorConfig(parsing: "mid,end1,pop")
        cfg.maxIterations = 1
        let r = CellRouter(store: try store(), config: cfg)
        var refused = 0
        for req in Self.trips {
            do { let a = try r.route(req); XCTAssertEqual(a.stats.iterations, 1) } catch let e as RouteError { XCTAssertEqual(e.code, "not_converged"); refused += 1 }
        }
        XCTAssertGreaterThan(refused, 0)
    }

    #if canImport(Darwin)
    func testMappedCellsAndAMappedJoinRouteLikeTheOnesInMemory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cells-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = try store()
        s.scratchDirectory = dir
        let (g, _) = try CellJoin.join(try cells(s), scratch: dir)
        let engine = Engine(graph: g)
        for (i, req) in Self.trips.enumerated() { same(Self.whole.route(req), engine.route(req), "trip \(i)") }
        let r = CellRouter(store: s, config: CorridorConfig(parsing: "mid,end2,pop"))
        same(Self.whole.route(Self.trips[0]), try r.route(Self.trips[0]).response, "corridor loop")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [], "nothing is left in the scratch folder")
    }
    #endif

    func testARerouteUsesTheLoadedRoadsAndFetchesNothing() throws {
        final class Counting: CellFetcher {
            let inner = FileCellFetcher(root: CellTests.root)
            var online = true
            func fetch(_ path: String) throws -> Data {
                guard online else { throw CellError.io("offline") }
                return try inner.fetch(path)
            }
        }
        let f = Counting()
        let r = CellRouter(store: try CellStore(fetcher: f), config: CorridorConfig(parsing: "mid,end2,pop"))
        let req = Self.trips[0]
        XCTAssertNil(try r.reroute(req), "nothing is loaded yet")
        let first = try r.route(req).response
        f.online = false
        r.store.clearCache()
        let again = try XCTUnwrap(try r.reroute(req))
        same(first, again.response, "same request on the loaded roads")
    }

    func testATripOverTheLengthLimitIsRefusedBeforeAnyCellIsFetched() throws {
        final class Recording: CellFetcher {
            let inner = FileCellFetcher(root: CellTests.root)
            var asked: [String] = []
            func fetch(_ path: String) throws -> Data { asked.append(path); return try inner.fetch(path) }
        }
        let f = Recording()
        let r = CellRouter(store: try CellStore(fetcher: f), config: CorridorConfig(parsing: "mid,end2,pop"))
        r.maxTripKm = 400
        let durham = Coordinate(lat: 35.9940, lon: -78.8986), newYork = Coordinate(lat: 40.7128, lon: -74.0060)
        func refused(_ work: () throws -> Void, _ what: String) {
            XCTAssertThrowsError(try work(), what) { XCTAssertEqual(($0 as? RouteError)?.code, "trip_too_long", what) }
        }
        refused({ _ = try r.route(RouteRequest(origin: durham, destination: newYork)) }, "one long leg")
        var viaNewYork = RouteRequest(origin: durham, destination: durham)
        viaNewYork.waypoints = [newYork]
        refused({ _ = try r.route(viaNewYork) }, "ends close together, a stop far away")
        XCTAssertEqual(f.asked, ["cells.json"])

        // A trip under the limit routes; a reroute that is over it is refused and leaves the loaded roads usable.
        let req = Self.trips[0]
        let first = try r.route(req).response
        let fetched = f.asked.count
        var far = req
        far.destination = newYork
        refused({ _ = try r.reroute(far) }, "reroute on the loaded roads")
        refused({ _ = try r.route(far) }, "reroute that would fetch")
        XCTAssertEqual(f.asked.count, fetched)
        same(first, try XCTUnwrap(try r.reroute(req)).response, "the loaded roads are still there")

        r.maxTripKm = nil
        XCTAssertNoThrow(try r.checkLength(RouteRequest(origin: durham, destination: newYork)), "no limit unless one is set")
    }

    func testStopsAreSeededLikeTheEnds() throws {
        let (a, b) = (Self.trips[0], Self.trips[1])
        var req = a
        req.waypoints = [b.origin]
        let r = CellRouter(store: try store(), config: CorridorConfig(parsing: "mid,end2,pop"))
        same(Self.whole.route(req), try r.route(req).response, "one stop")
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

/// Cells made in memory, a few nodes each, for rules the Durham fixture does not contain: other time zones, two bans on one turn.
final class CellJoinRuleTests: XCTestCase {
    /// A conditional "no motor vehicles" row that holds from `from` to `to` o'clock, every day, in the cell's zone 0.
    struct Rule { let key: UInt8 = 0; var from: Int, to: Int
        var mask: [UInt8] {
            var m = [UInt8](repeating: 0, count: 84)
            for d in 0..<7 { for q in (from * 4)..<(to * 4) { let b = d * 96 + q; m[b / 8] |= 1 << UInt8(b % 8) } }
            return m
        }
    }
    struct Ban { var edges: [(way: UInt64, src: UInt64, tgt: UInt64)], applies: UInt32 = 0, except: UInt32 = 0, rule: Int? = nil }

    /// One cell: nodes with OSM ids, edges inside it (source, target, way; `rule` indexes `rules`), and turn bans.
    func cell(x: Int, zone: String, nodes: [UInt64], edges: [(src: Int, tgt: Int, way: UInt64, rule: Int?)], rules: [Rule] = [], bans: [Ban] = []) throws -> CellFile {
        func bytes<T>(_ a: [T]) -> Data { a.withUnsafeBytes { Data($0) } }
        var arrays: [(String, String, [Int], Data)] = []
        func add<T>(_ name: String, _ dt: String, _ a: [T], shape: [Int]? = nil) { arrays.append((name, dt, shape ?? [a.count], bytes(a))) }
        let es = edges.sorted { $0.src < $1.src }, m = es.count
        var first = [UInt32](repeating: 0, count: nodes.count + 1)
        for e in es { first[e.src + 1] += 1 }
        for i in 0..<nodes.count { first[i + 1] += first[i] }
        var attrs = [UInt32](repeating: 0, count: 8), attr: [UInt32] = [], flags: [UInt16] = []
        for e in es {
            guard let r = e.rule else { attr.append(0); flags.append(0); continue }
            attr.append(UInt32(attrs.count / 8)); flags.append(512)
            attrs += [0, 0, 0, 0, NONE, UInt32(r), 1, 0]
        }
        var conds = Data(), weeks: [UInt8] = []
        for (i, r) in rules.enumerated() {
            conds.append(contentsOf: [r.key, 0, 0, 0]); conds.append(bytes([UInt32(0), UInt32(0), UInt32(i), UInt32(0), UInt32(0)]))
            weeks += r.mask
        }
        add("n_osm", "<u8", nodes); add("n_latlon", "<i4", nodes.flatMap { [Int32(350_000_000), Int32(truncatingIfNeeded: -800_000_000 + Int($0) * 10_000)] })
        add("n_flags", "<u2", [UInt16](repeating: 0, count: nodes.count)); add("first_out", "<u4", first)
        add("e_tgt", "<u4", es.map { UInt32($0.tgt) }); add("e_w", "<u4", [UInt32](repeating: 10_000, count: m)); add("e_len", "<u4", [UInt32](repeating: 1_000, count: m))
        add("e_flags", "<u2", flags); add("e_rc", "|u1", [UInt8](repeating: 3, count: m)); add("e_sp", "|u1", [UInt8](repeating: 50, count: m))
        add("e_way", "<u8", es.map(\.way)); add("e_kord", "|u1", [UInt8](repeating: 0, count: m))
        add("e_gf", "<u4", [UInt32](repeating: NONE, count: m)); add("e_gc", "<u2", [UInt16](repeating: 0, count: m))
        add("e_attr", "<u4", attr); add("e_label", "<u4", [UInt32](repeating: 0, count: m))
        add("b_edge", "<u4", [UInt32]()); add("b_osm", "<u8", [UInt64]()); add("b_cell", "<u4", [UInt32]())
        add("geom", "<i4", [Int32]()); add("attrs", "<u4", attrs); add("lanes", "<u2", [UInt16]())
        arrays.append(("conds", "|u1", [conds.count], conds)); add("weeks", "|u1", weeks)
        add("labels", "<u4", [UInt32](repeating: 0, count: 4)); add("signs", "<u4", [UInt32](repeating: 0, count: 2))
        add("strings", "|u1", [UInt8](repeating: 0, count: 2)); add("feat", "|u1", [UInt8]())
        add("tr_meta", "<u4", bans.flatMap { [UInt32($0.edges.count), $0.applies, $0.except, $0.rule.map(UInt32.init) ?? NONE] })
        var trKeys: [UInt64] = []
        for b in bans { for e in b.edges { trKeys += [e.way, e.src, e.tgt, 0] } }
        add("tr_keys", "<u8", trKeys)
        add("tr_cell", "<u4", bans.flatMap { $0.edges.map { _ in UInt32(x) << 16 } })
        var rows: [[Any]] = [], body = Data()
        for (name, dt, shape, d) in arrays {
            rows.append([name, dt, shape, body.count, "raw", d.count]); body.append(d)
            body.append(Data(count: (16 - body.count % 16) % 16))
        }
        let meta: [String: Any] = ["level": "local", "zoom": 10, "x": x, "y": 0, "nodes": nodes.count, "edges": m, "country": "US", "timezones": [zone]]
        let head = try JSONSerialization.data(withJSONObject: ["meta": meta, "arrays": rows])
        var out = Data("LBCL".utf8)
        out.append(contentsOf: [1, 0, 0, 0]); out.append(bytes([UInt32(head.count)])); out.append(head); out.append(body)
        return try CellFile(out)
    }

    func closedWays(_ g: Graph, at iso: String) -> Set<UInt64> {
        let f = VehicleFilter(g, nil, at: ISO8601DateFormatter().date(from: iso)!)
        return Set(f.blocks((0..<UInt32(g.edgeCount)).filter { g.flags(Int($0)) & 512 != 0 }).keys.map { g.wayId(Int($0)) })
    }

    /// The same rule, "closed 07:00 to 09:00", on a road in New York time and on a road in Chicago time.
    func testATimeLimitedRuleIsReadInItsOwnCellsZone() throws {
        let rush = Rule(from: 7, to: 9)
        let east = try cell(x: 1, zone: "America/New_York", nodes: [1, 2], edges: [(0, 1, 100, 0)], rules: [rush])
        let west = try cell(x: 2, zone: "America/Chicago", nodes: [3, 4], edges: [(0, 1, 200, 0)], rules: [rush])
        for cells in [[east, west], [west, east]] {
            let g = try CellJoin.join(cells).graph
            XCTAssertEqual(Set(g.metadata["timezones"] as! [String]), ["America/New_York", "America/Chicago"])
            XCTAssertEqual(closedWays(g, at: "2026-12-16T12:30:00Z"), [100], "07:30 in New York, 06:30 in Chicago")
            XCTAssertEqual(closedWays(g, at: "2026-12-16T14:30:00Z"), [200], "09:30 in New York, 08:30 in Chicago")
            XCTAssertEqual(closedWays(g, at: "2026-12-16T17:00:00Z"), [], "midday in both")
        }
    }

    func testCellsOfOneZoneShareOneEntry() throws {
        let a = try cell(x: 1, zone: "America/Denver", nodes: [1, 2], edges: [(0, 1, 100, 0)], rules: [Rule(from: 7, to: 9)])
        let b = try cell(x: 2, zone: "America/Denver", nodes: [3, 4], edges: [(0, 1, 200, 0)], rules: [Rule(from: 7, to: 9)])
        XCTAssertEqual(try CellJoin.join([a, b]).graph.metadata["timezones"] as? [String], ["America/Denver"])
    }

    /// Two restriction relations on one turn: a time-limited one for everyone and a permanent one for trucks. Both must survive the join.
    func testTwoBansOnTheSameTurnAreBothKept() throws {
        let turn = [(way: UInt64(100), src: UInt64(1), tgt: UInt64(2)), (way: UInt64(101), src: UInt64(2), tgt: UInt64(3))]
        let c = try cell(x: 1, zone: "America/New_York", nodes: [1, 2, 3], edges: [(0, 1, 100, nil), (1, 2, 101, nil)], rules: [Rule(from: 7, to: 9)],
                         bans: [Ban(edges: turn, rule: 0), Ban(edges: turn, applies: 1), Ban(edges: turn, applies: 1)])
        let (g, st) = try CellJoin.join([c])
        XCTAssertEqual(st.restrictions, 2, "the exact repeat is dropped, the truck ban is not")
        XCTAssertEqual(g.restrictionStats.hgvOnly, 1)
        XCTAssertEqual(g.restrictionStats.conditional, 1)
        // at midday the time-limited ban does not apply; the truck ban still has to be there for a truck
        var truck = Vehicle(); truck.hgv = true
        let off = VehicleFilter(g, truck, at: ISO8601DateFormatter().date(from: "2026-12-16T17:00:00Z")!).inactiveRestrictions()
        XCTAssertEqual(off.count, 1)
    }
}
