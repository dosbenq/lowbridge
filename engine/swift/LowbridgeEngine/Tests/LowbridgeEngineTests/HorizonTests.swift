import Foundation
import XCTest
@testable import LowbridgeEngine
@testable import LowbridgeHorizon

final class HorizonTests: XCTestCase {
    /// Main Street runs north 0-1-2-3-4-5-6 (dead end at 6). At 2: Elm Street east (the right turn onto it from Main
    /// northbound is banned) and one-way Oak Street west (into Main only). At 4 (signals): Pine Street east
    /// (tertiary) to 9-10-12, with Ash Street north at 9.
    static func town() -> (Fixture, [String: Int]) {
        var f = Fixture()
        f.nodes = [(36.000, -78.900), (36.001, -78.900), (36.002, -78.900), (36.003, -78.900), (36.004, -78.900), (36.005, -78.900),
                   (36.006, -78.900), (36.002, -78.8988), (36.002, -78.9012), (36.004, -78.8988), (36.004, -78.8976), (36.0052, -78.8988),
                   (36.004, -78.8964)]
        f.signals = [4]
        var idx: [String: Int] = [:]
        func way(_ u: Int, _ v: Int, _ len: UInt32, _ name: String, _ cls: UInt8, oneway: Bool = false) {
            f.edges.append(FxEdge(u: u, v: v, w: len * 100, lenDm: len, flags: oneway ? 1 << 10 : 0, roadClass: cls, name: name, way: UInt64(100 + f.edges.count)))
            idx["\(u)-\(v)"] = f.edges.count - 1
            if !oneway {
                f.edges.append(FxEdge(u: v, v: u, w: len * 100, lenDm: len, roadClass: cls, name: name, way: UInt64(99 + f.edges.count)))
                idx["\(v)-\(u)"] = f.edges.count - 1
            }
        }
        for k in 0..<6 { way(k, k + 1, 1106, "Main Street", 3) }
        way(2, 7, 1080, "Elm Street", 6); way(8, 2, 1080, "Oak Street", 6, oneway: true)
        way(4, 9, 1080, "Pine Street", 4); way(9, 10, 1080, "Pine Street", 4); way(10, 12, 1080, "Pine Street", 4)
        way(9, 11, 1326, "Ash Street", 6)
        f.restrictions = [[idx["1-2"]!, idx["2-7"]!]]
        let ids = f.ids
        return (f, idx.mapValues { ids[$0] })
    }

    func horizon(_ f: Fixture, _ c: HorizonConfig, _ name: String = #function) throws -> Horizon {
        let p = tmpPath(name); try f.write(p)
        return Horizon(graph: try Graph(path: p), config: c)
    }

    static let t0 = Date(timeIntervalSince1970: 1_797_400_000)
    func fix(_ e: Int?, _ off: Double, _ s: Int) -> MatchedFix {
        MatchedFix(edge: e, edge_offset_m: off, heading_deg: nil, speed_mps: 12, time: Self.t0.addingTimeInterval(Double(s)), accuracy_m: 5)
    }

    /// Spec invariants (HorizonStore.invariantViolations) and no store rejections.
    func checkInvariants(_ h: Horizon, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(h.store.invariantViolations(), [], file: file, line: line)
        XCTAssertEqual(h.storeErrors, 0, file: file, line: line)
    }

    /// Message-sequence snapshot: create, advance (extend, trim), dead end, turn (branch switch + refill update),
    /// U-turn, no match, match again, off-horizon. Golden file: Horizon/sequence.jsonl (LB_RECORD=1 rewrites it).
    func testMessageSequenceSnapshot() throws {
        let (f, e) = Self.town()
        let h = try horizon(f, HorizonConfig(ahead_m: 300, trailing_m: 100, sub_path_m: 150, min_probability: 0.03, max_depth: 2))
        let fixes = [fix(e["0-1"], 50, 0), fix(e["1-2"], 49.4, 9), fix(e["2-3"], 79, 21), fix(e["3-4"], 88.2, 31), fix(e["4-9"], 20, 38),
                     fix(e["9-4"], 80, 45), fix(nil, 0, 46), fix(e["0-1"], 10, 47), fix(e["8-2"], 30, 52)]
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        var lines: [String] = [], replay = HorizonStore(), types: [[String]] = []
        for x in fixes {
            let msgs = h.update(fix: x)
            types.append(msgs.map(\.type))
            for m in msgs {
                let json = try enc.encode(m)
                lines.append(String(decoding: json, as: UTF8.self))
                try replay.apply(try JSONDecoder().decode(HorizonMessage.self, from: json))  // JSON round trip
            }
            XCTAssertEqual(replay.snapshot, h.store.snapshot)
            checkInvariants(h)
        }
        XCTAssertEqual(types, [
            ["reset", "meta", "path", "position"],
            ["position", "extend", "path"],
            ["position", "trim", "extend"],
            ["position", "trim", "extend"],
            ["branch_switch", "position", "trim", "extend", "path", "update"],
            ["reset", "meta", "path", "path", "path", "position"],
            ["reset", "meta"],
            ["path", "position"],
            ["reset", "meta", "path", "path", "path", "position"],
        ])
        let resets = lines.compactMap { try? JSONDecoder().decode(HorizonMessage.self, from: Data($0.utf8)) }.compactMap { m -> String? in
            if case .reset(let r) = m.body { return r.reason }; return nil }
        XCTAssertEqual(resets, ["start", "u_turn", "no_match", "off_horizon"])
        let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Horizon/sequence.jsonl")
        let text = lines.joined(separator: "\n") + "\n"
        if ProcessInfo.processInfo.environment["LB_RECORD"] != nil {
            try FileManager.default.createDirectory(at: golden.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: golden, atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(text, try String(contentsOf: golden, encoding: .utf8))
    }

    func testRestrictionsOneWaysAndBranchSwitch() throws {
        let (f, e) = Self.town()
        let h = try horizon(f, HorizonConfig(ahead_m: 600, trailing_m: 100, sub_path_m: 150, min_probability: 0.03, max_depth: 2))
        _ = h.update(fix: fix(e["0-1"], 50, 0))
        let main = try XCTUnwrap(h.store.mainPath)
        let j2 = try XCTUnwrap(main.junctions.first { $0.node == 2 })
        XCTAssertEqual(j2.branches.map(\.edge).sorted(), [e["2-3"]!, e["2-7"]!].sorted())  // no U-turn, no Oak (one-way in)
        let elm = try XCTUnwrap(j2.branches.first { $0.edge == e["2-7"] })
        XCTAssertFalse(elm.allowed); XCTAssertNil(elm.path_id); XCTAssertEqual(elm.probability, 0)
        let j4 = try XCTUnwrap(main.junctions.first { $0.node == 4 })
        XCTAssertEqual(j4.control, "traffic_signals")
        let pine = try XCTUnwrap(j4.branches.first { $0.edge == e["4-9"] })
        XCTAssertEqual(pine.turn_angle_deg, 90, accuracy: 1)
        XCTAssertLessThan(pine.probability, 0.5)
        let pid = try XCTUnwrap(pine.path_id)
        let before = h.store.paths[pid]!
        _ = h.update(fix: fix(e["3-4"], 60, 30))
        // Turn onto Pine: the sub-path becomes the main path with its id and offsets, and is not rebuilt.
        let msgs = h.update(fix: fix(e["4-9"], 30, 40))
        XCTAssertEqual(msgs.first?.type, "branch_switch")
        let now = try XCTUnwrap(h.store.mainPath)
        XCTAssertEqual(now.id, pid); XCTAssertNil(now.parent_id); XCTAssertEqual(now.probability, 1)
        XCTAssertEqual(Array(now.edges.prefix(before.edges.count)), before.edges)
        XCTAssertNil(h.store.paths[main.id])
        XCTAssertEqual(h.store.position?.offset_m, 30)
        checkInvariants(h)
    }

    /// The store recomputes every descendant's probability after a junction `update` and when a trim re-roots the main path.
    func testStoreRecomputesSubtree() throws {
        func edge(_ id: Int, _ at: Double) -> HorizonEdge { HorizonEdge(edge: id, osm_way_id: 0, start_m: at, length_m: 100) }
        func br(_ cont: Bool, _ pid: UInt32?, _ p: Double) -> HorizonBranch {
            HorizonBranch(continuation: cont, path_id: pid, edge: 0, osm_way_id: 0, turn_angle_deg: 0, probability: p, allowed: true,
                          road_class: "residential", road: "", lane_indices: nil, on_route: false)
        }
        func path(_ id: UInt32, _ parent: UInt32?, _ at: Double?, _ js: [HorizonJunction]) -> HorizonPath {
            HorizonPath(id: id, parent_id: parent, parent_offset_m: at, probability: 0, on_route: false, route_offset_m: nil, start_m: 0,
                        end_m: 200, end: "open", edges: [edge(1, 0), edge(2, 100)], junctions: js, profiles: HorizonProfiles(road: nil))
        }
        var s = HorizonStore(), seq: UInt64 = 0
        func send(_ b: HorizonMessage.Body) throws { seq += 1; try s.apply(HorizonMessage(epoch: 1, seq: seq, body: b)) }
        try send(.reset(HorizonReset(reason: "start")))
        try send(.path(path(1, nil, nil, [HorizonJunction(offset_m: 100, node: 1, branches: [br(true, 1, 0.7), br(false, 2, 0.3)])])))
        try send(.path(path(2, 1, 100, [HorizonJunction(offset_m: 100, node: 2, branches: [br(true, 2, 0.5), br(false, 3, 0.5)])])))
        try send(.path(path(3, 2, 100, [])))
        XCTAssertEqual(s.paths[3]!.probability, 0.15, accuracy: 1e-12)
        try send(.update(HorizonUpdate(path_id: 1, junction_offset_m: 100, branches: [br(true, 1, 0.6), br(false, 2, 0.4)])))
        XCTAssertEqual(s.paths[2]!.probability, 0.4, accuracy: 1e-12)
        XCTAssertEqual(s.paths[3]!.probability, 0.2, accuracy: 1e-12)
        try send(.update(HorizonUpdate(path_id: 2, junction_offset_m: 100, branches: [br(true, 2, 0.9), br(false, 3, 0.1)])))
        XCTAssertEqual(s.paths[3]!.probability, 0.04, accuracy: 1e-12)
        try send(.position(HorizonPosition(path_id: 1, offset_m: 50, edge: 1, edge_offset_m: 50, lat: 0, lon: 0, speed_mps: 10, time: "t")))
        try send(.branchSwitch(HorizonBranchSwitch(from_path_id: 1, to_path_id: 2, junction_offset_m: 100, reason: "turned")))
        try send(.position(HorizonPosition(path_id: 2, offset_m: 10, edge: 1, edge_offset_m: 10, lat: 0, lon: 0, speed_mps: 10, time: "t")))
        try send(.trim(HorizonTrim(cuts: [], removed: [1])))
        XCTAssertNil(s.paths[1]); XCTAssertNil(s.paths[2]!.parent_id)
        XCTAssertEqual(s.paths[2]!.probability, 1); XCTAssertEqual(s.paths[3]!.probability, 0.1, accuracy: 1e-12)
        XCTAssertThrowsError(try s.apply(HorizonMessage(epoch: 1, seq: seq + 2, body: .reset(HorizonReset(reason: "start")))))
        XCTAssertNoThrow(try s.apply(HorizonMessage(epoch: 2, seq: seq + 5, body: .reset(HorizonReset(reason: "start")))))  // resync
        XCTAssertTrue(s.paths.isEmpty)
    }

    func testRouteModeFollowsRoute() throws {
        let (f, e) = Self.town()
        let h = try horizon(f, HorizonConfig(ahead_m: 600, trailing_m: 100, sub_path_m: 150, min_probability: 0.10, max_depth: 1))
        _ = h.update(fix: fix(e["0-1"], 50, 0))
        let msgs = h.setRoute(HorizonRoute(edges: [e["0-1"]!, e["1-2"]!, e["2-3"]!, e["3-4"]!, e["4-9"]!, e["9-11"]!], start_offset_m: 20))
        XCTAssertEqual(msgs.prefix(2).map(\.type), ["reset", "meta"])
        let main = try XCTUnwrap(h.store.mainPath)
        XCTAssertTrue(main.on_route); XCTAssertEqual(main.route_offset_m, -20)
        XCTAssertEqual(main.edges.map(\.edge), [e["0-1"]!, e["1-2"]!, e["2-3"]!, e["3-4"]!, e["4-9"]!, e["9-11"]!])
        XCTAssertEqual(main.end, "destination")
        let j4 = try XCTUnwrap(main.junctions.first { $0.node == 4 })
        let onRoute = try XCTUnwrap(j4.branches.first { $0.continuation })
        XCTAssertEqual(onRoute.edge, e["4-9"]); XCTAssertEqual(onRoute.probability, 0.9); XCTAssertTrue(onRoute.on_route)
        // Off-route branch: built on its free-drive probability (Main ahead, well above min_probability).
        XCTAssertNotNil(j4.branches.first { $0.edge == e["4-5"] }?.path_id)
        checkInvariants(h)
    }

    /// horizon.md worked example on the real graph (data/m3, git-ignored): North Duke Street at Stadium Drive.
    func testWorkedExampleNC() throws {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let path = ProcessInfo.processInfo.environment["LB_NC_GRAPH_M3"] ?? root.appendingPathComponent("data/m3/north-carolina.graph").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no NC graph at \(path)")
        let h = Horizon(graph: try Graph(path: path), config: HorizonConfig(ahead_m: 250, trailing_m: 100, sub_path_m: 150, min_probability: 0.01, max_depth: 1))
        _ = h.update(fix: fix(2935319, 95.2, 0))
        let p1 = try XCTUnwrap(h.store.mainPath)
        XCTAssertEqual(p1.edges.map(\.edge), [2935319, 2935378, 2935387])
        XCTAssertEqual(p1.end_m, 348.0)
        XCTAssertEqual(h.store.position?.offset_m, 95.2)
        let j = try XCTUnwrap(p1.junctions.first { $0.node == 1269947 })
        XCTAssertEqual(j.offset_m, 245.2); XCTAssertEqual(j.osm_node_id, 170587535); XCTAssertEqual(j.control, "traffic_signals")
        let angles = Dictionary(uniqueKeysWithValues: j.branches.map { ($0.edge, $0.turn_angle_deg) })
        XCTAssertEqual(angles[2935378]!, 1, accuracy: 1); XCTAssertEqual(angles[2935379]!, 102, accuracy: 1); XCTAssertEqual(angles[2935377]!, -78, accuracy: 1)
        XCTAssertEqual(j.branches.first { $0.continuation }?.edge, 2935378)
        let p2 = try XCTUnwrap(h.store.paths[try XCTUnwrap(j.branches.first { $0.edge == 2935379 }?.path_id)])
        XCTAssertEqual(p2.edges.map(\.edge), [2935379, 2935393]); XCTAssertEqual(p2.end_m, 152.9)
        checkInvariants(h)
    }
}
