import Foundation
import XCTest
@testable import LowbridgeEngine
@testable import LowbridgeHorizon

/// LB-048: the junction-choice store, the blend with the rule weights, the recorder and the file.
final class DrivingHistoryTests: XCTestCase {
    /// A T-junction at node 1 (OSM id 1001). Main Street (way 500, both directions share the id) runs west-east through
    /// it, Side Street (way 600) comes in from the south, and a short stub (way 700) continues south of node 3.
    /// West and east have the same way id, so only the direction part of the key tells a left from a right turn.
    func tee() throws -> (Graph, [String: Int]) {
        var f = Fixture()
        f.nodes = [(36.0000, -78.9010), (36.0000, -78.9000), (36.0000, -78.8990), (35.9990, -78.9000), (35.9980, -78.9000)]
        f.osmNodes = [1000, 1001, 1002, 1003, 1004]
        func way(_ u: Int, _ v: Int, _ id: UInt64, _ name: String) {
            f.road(u, v, 1000, name: name)
            f.edges[f.edges.count - 2].way = id; f.edges[f.edges.count - 1].way = id
        }
        way(0, 1, 500, "Main Street"); way(1, 2, 500, "Main Street"); way(3, 1, 600, "Side Street"); way(4, 3, 700, "Stub Road")
        let ids = f.ids, all = f.edges
        var e: [String: Int] = [:]
        for (i, x) in all.enumerated() { e["\(x.u)-\(x.v)"] = ids[i] }
        let p = tmpPath("history"); try f.write(p)
        return (try Graph(path: p), e)
    }

    func tmpDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    // MARK: blend

    func testBlendKeepsBranchesNormalisedAndZerosAtZero() {
        let rule = [0.7, 0.2, 0.1, 0.0]
        XCTAssertEqual(PathBlend.blend(rule: rule, counts: [0, 0, 0, 0]), rule)  // no counts: the rules, untouched
        XCTAssertEqual(PathBlend.blend(rule: rule, counts: [0, 0, 0, 5]), rule)  // counts on a ruled-out branch are ignored
        for counts in [[0, 3, 0, 0], [1, 1, 8, 0], [0.5, 0, 0, 0], [20, 4, 1, 3]] {
            for k in [0.5, 2, 8] {
                let p = PathBlend.blend(rule: rule, counts: counts, k: k)
                XCTAssertEqual(p.reduce(0, +), 1, accuracy: 1e-12)
                XCTAssertEqual(p[3], 0)
                XCTAssertTrue(p.allSatisfy { $0 >= 0 })
            }
        }
    }

    /// The numbers in the doc comment: with k = 2 a turn at 0.10 against a favourite at 0.80 wins on the 2nd visit, not the 1st.
    func testHabitOvertakesTheRulesOnTheSecondVisit() {
        let rule = [0.8, 0.1, 0.1]
        let one = PathBlend.blend(rule: rule, counts: [0, 1, 0]), two = PathBlend.blend(rule: rule, counts: [0, 2, 0])
        XCTAssertLessThan(one[1], one[0]); XCTAssertEqual(one[1], 0.4, accuracy: 1e-12)
        XCTAssertGreaterThan(two[1], two[0]); XCTAssertEqual(two[1], 0.55, accuracy: 1e-12); XCTAssertEqual(two[0], 0.4, accuracy: 1e-12)
        // A branch never taken keeps a floor of k * rule / (k + maxTotal).
        let many = PathBlend.blend(rule: rule, counts: [0, DrivingHistory.maxTotal, 0])
        XCTAssertEqual(many[0], 2 * 0.8 / (2 + DrivingHistory.maxTotal), accuracy: 1e-12)
    }

    // MARK: store

    func testCountsAreCappedPerContextAndFadeOlderChoices() {
        var h = DrivingHistory()
        for _ in 0..<100 { h.record(JunctionChoice(context: "c", choice: "a")) }
        for _ in 0..<30 { h.record(JunctionChoice(context: "c", choice: "b")) }
        let n = h.counts(context: "c")!
        XCTAssertLessThanOrEqual(n.values.reduce(0, +), DrivingHistory.maxTotal + 1e-9)
        XCTAssertGreaterThan(n["b"]!, n["a"]!)  // the newer habit now outweighs the older one
    }

    func testContextCountIsCappedLeastRecentlyUpdatedFirst() {
        var h = DrivingHistory()
        for i in 0..<(DrivingHistory.maxContexts + 3) { h.record(JunctionChoice(context: "c\(i)", choice: "a")) }
        XCTAssertEqual(h.contextCount, DrivingHistory.maxContexts)
        XCTAssertNil(h.counts(context: "c0")); XCTAssertNil(h.counts(context: "c2"))
        XCTAssertNotNil(h.counts(context: "c3"))
        h.clear()
        XCTAssertTrue(h.isEmpty)
    }

    // MARK: recorder

    func testRecorderKeysSurviveAndTellLeftFromRight() throws {
        let (g, e) = try tee()
        let left = try XCTUnwrap(g.junctionChoice(from: e["3-1"]!, to: e["1-0"]!)), right = try XCTUnwrap(g.junctionChoice(from: e["3-1"]!, to: e["1-2"]!))
        XCTAssertEqual(g.wayId(e["1-0"]!), g.wayId(e["1-2"]!))  // the same way id on both sides
        XCTAssertEqual(left.context, right.context)
        XCTAssertEqual(left.context, "1001/600/0")  // OSM node, incoming way, arriving heading north
        XCTAssertEqual(left.choice, "500/6"); XCTAssertEqual(right.choice, "500/2")  // west, east
        XCTAssertNil(g.junctionChoice(from: e["3-1"]!, to: e["1-3"]!))   // the U-turn
        XCTAssertNil(g.junctionChoice(from: e["4-3"]!, to: e["3-1"]!))   // node 3 has one way forward
        XCTAssertNil(g.junctionChoice(from: e["3-1"]!, to: e["4-3"]!))   // not connected
    }

    func testRecorderRecordsEachCrossingOnceAndBridgesOneSkippedEdge() throws {
        let (g, e) = try tee()
        var r = JunctionRecorder()
        XCTAssertEqual(r.observe(edge: e["4-3"], graph: g), [])
        XCTAssertEqual(r.observe(edge: e["4-3"], graph: g), [])         // the same edge again: nothing
        XCTAssertEqual(r.observe(edge: e["3-1"], graph: g), [])         // node 3 is not a junction
        XCTAssertEqual(r.observe(edge: e["1-2"], graph: g).map(\.choice), ["500/2"])
        XCTAssertEqual(r.observe(edge: nil, graph: g), [])              // no match: start over
        XCTAssertEqual(r.observe(edge: e["1-0"], graph: g), [])
        r.reset()
        XCTAssertEqual(r.observe(edge: e["4-3"], graph: g), [])
        XCTAssertEqual(r.observe(edge: e["1-0"], graph: g).map(\.choice), ["500/6"])  // 3-1 was skipped between two fixes
        var q = JunctionRecorder()
        _ = q.observe(edge: e["1-0"], graph: g)
        XCTAssertEqual(q.observe(edge: e["3-1"], graph: g), [])         // not connected, no single edge between them
    }

    // MARK: horizon

    func horizon(_ g: Graph, history: DrivingHistory?) -> Horizon {
        let h = Horizon(graph: g, config: HorizonConfig(ahead_m: 300, trailing_m: 100, sub_path_m: 150, min_probability: 0.03, max_depth: 1))
        h.history = history
        return h
    }
    func at(_ e: Int, _ off: Double) -> MatchedFix { MatchedFix(edge: e, edge_offset_m: off, speed_mps: 10, time: HorizonTests.t0) }

    func junction(_ h: Horizon) throws -> HorizonJunction { try XCTUnwrap(h.store.mainPath?.junctions.first { $0.osm_node_id == 1001 }) }

    func testHorizonBlendsLearnedChoices() throws {
        let (g, e) = try tee()
        // Rules alone: west and east are equal, so the lower edge id continues.
        let base = horizon(g, history: nil)
        _ = base.update(fix: at(e["3-1"]!, 20))
        let b0 = try junction(base)
        XCTAssertEqual(b0.branches.first { $0.continuation }?.edge, min(e["1-0"]!, e["1-2"]!))
        let other = b0.branches.first { !$0.continuation }!.edge
        let choice = other == e["1-0"]! ? "500/6" : "500/2"
        let ctx = "1001/600/0"
        var hist = DrivingHistory()
        hist.record(JunctionChoice(context: ctx, choice: choice))
        let h1 = horizon(g, history: hist)
        _ = h1.update(fix: at(e["3-1"]!, 20))
        let one = try junction(h1)
        XCTAssertEqual(one.branches.reduce(0) { $0 + $1.probability }, 1, accuracy: 1e-9)
        XCTAssertEqual(one.branches.first { $0.continuation }?.edge, other)  // equal rules: one visit tips it
        XCTAssertEqual(one.branches.first { $0.edge == other }!.probability, 2 / 3, accuracy: 0.002)
        XCTAssertEqual(h1.store.invariantViolations(), []); XCTAssertEqual(h1.storeErrors, 0)
        // A different approach (from the west) has no counts: unchanged.
        let w = horizon(g, history: hist)
        _ = w.update(fix: at(e["0-1"]!, 20))
        let w0 = horizon(g, history: nil)
        _ = w0.update(fix: at(e["0-1"]!, 20))
        XCTAssertEqual(w.store.snapshot, w0.store.snapshot)
    }

    func testEmptyHistoryChangesNothing() throws {
        let (g, e) = try tee()
        let a = horizon(g, history: nil), b = horizon(g, history: DrivingHistory())
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        for f in [at(e["4-3"]!, 20), at(e["3-1"]!, 50), at(e["1-2"]!, 30)] {
            XCTAssertEqual(try enc.encode(a.update(fix: f)), try enc.encode(b.update(fix: f)))
        }
    }

    // MARK: file

    func testFileRoundTripBackupFlagFlushAndClear() throws {
        let file = DrivingHistoryFile(url: try tmpDir().appending(path: "driving-history.json"))
        var s = DrivingHistoryStorage(file: file)
        s.record([JunctionChoice(context: "1/2/3", choice: "4/5")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))  // kept in memory until the flush
        s.flush()
        #if canImport(ObjectiveC)  // the backup-exclusion flag is an Apple file attribute; a no-op on Linux
        XCTAssertEqual(try file.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        #endif
        s.record([JunctionChoice(context: "1/2/3", choice: "4/5")]); s.flush()  // an atomic rewrite keeps the flag
        #if canImport(ObjectiveC)  // the backup-exclusion flag is an Apple file attribute; a no-op on Linux
        XCTAssertEqual(try file.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        #endif
        XCTAssertEqual(DrivingHistoryStorage(file: file).history.counts(context: "1/2/3"), ["4/5": 2])
        s.clear()
        XCTAssertTrue(s.history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertTrue(DrivingHistoryStorage(file: file).history.isEmpty)
        s.flush()  // nothing recorded since the clear: no file comes back
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
    }

    func testUnreadableOrNewerFileLoadsEmpty() throws {
        let url = try tmpDir().appending(path: "driving-history.json")
        try Data("not json".utf8).write(to: url)
        XCTAssertTrue(DrivingHistoryFile(url: url).load().isEmpty)
        try Data(#"{"version":2,"clock":1,"contexts":{"a":{"t":1,"n":{"b":1}}}}"#.utf8).write(to: url)
        XCTAssertTrue(DrivingHistoryFile(url: url).load().isEmpty)
    }
}
