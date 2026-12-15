import Foundation
import XCTest
@testable import LowbridgeEngine
@testable import LowbridgeHorizon

/// Horizon profiles (LB-045) on small graphs written by `Fixture`.
final class HorizonProfileTests: XCTestCase {
    /// Main Street runs north 0-1-2-3-4-5-10 (110 m edges); Side Street leaves node 3 to the east (6, then 7 and 8); West Road leaves 4.
    ///   e01: way 100, 2 lanes, 35 mph.          e12: way 100, 3 lanes, maxheight 3.5 m, a level crossing at its middle.
    ///   e23: way 101, 2 lanes, maxheight 3.5 m, turn:lanes through | through;right, signals at node 3.
    ///   e34: way 102, 2 lanes, 25 mph.          e45: way 102, five shape points on a 50 m radius to the right.   e5-10: straight.
    ///   e36: Side Street, stop sign at node 6.   e4-9: West Road.   Gradient: +5 % everywhere, e23's first step unknown.
    static func fixture() -> (Fixture, [String: Int]) {
        var f = Fixture(); f.minor = 3
        f.nodes = [(36.000, -78.900), (36.001, -78.900), (36.002, -78.900), (36.003, -78.900), (36.004, -78.900), (36.005, -78.900),
                   (36.003, -78.8988), (36.003, -78.8976), (36.0042, -78.8988), (36.004, -78.9012), (36.006, -78.900)]
        f.attrs += [attrRecord(height: 350, lanes: 3), attrRecord(height: 350, lanes: 2, turnLanes: (0, 2)), attrRecord(lanes: 2), attrRecord(lanes: 1)]
        f.lanes = [0x0001, 0x0011]  // through | through;right
        var idx: [String: Int] = [:]
        func way(_ u: Int, _ v: Int, _ w: UInt64, _ name: String, _ cls: UInt8, attr: UInt32 = 3, flags: UInt16 = 0, kmh: UInt8 = 56, shape: [(Double, Double)] = []) {
            f.edges.append(FxEdge(u: u, v: v, w: 11000, lenDm: 1100, flags: flags, roadClass: cls, name: name, shape: shape, attr: attr, way: w, speedKmh: kmh))
            idx["\(u)-\(v)"] = f.edges.count - 1
        }
        let tagged: UInt16 = 0x80 | 0x800 | 0x100  // maxspeed in mph, vehicle limits
        way(0, 1, 100, "Main Street", 3, attr: 3, flags: 0x80 | 0x800)
        way(1, 2, 100, "Main Street", 3, attr: 1, flags: tagged)
        way(2, 3, 101, "Main Street", 3, attr: 2, flags: tagged)
        way(3, 4, 102, "Main Street", 3, attr: 3, flags: 0x80 | 0x800, kmh: 40)
        var bend: [(Double, Double)] = []
        for i in 1...5 { bend.append((36.004 + 0.0002 * Double(i), -78.900 + 0.00002 * Double(i * i))) }
        way(4, 5, 102, "Main Street", 3, attr: 3, flags: 0x80 | 0x800, kmh: 40, shape: bend)
        way(5, 10, 103, "Main Street", 3, attr: 3, flags: 0x80 | 0x800, kmh: 40)
        way(3, 6, 500, "Side Street", 6, attr: 4); way(6, 7, 501, "Side Street", 6); way(6, 8, 502, "Side Street", 6)
        way(4, 9, 600, "West Road", 6)
        f.curvature = [83, 83, 83, 83, 83]  // radius 50 m, to the right
        f.features = [(edge: idx["2-3"]!, frac: 1, type: 3, dir: 2, detail: ""), (edge: idx["3-6"]!, frac: 1, type: 1, dir: 1, detail: ""),
                      (edge: idx["1-2"]!, frac: 0.5, type: 4, dir: 2, detail: "full")]
        let order = f.edges.indices.sorted { (f.edges[$0].u, $0) < (f.edges[$1].u, $1) }
        for i in order { for j in 0..<max(1, (Int(f.edges[i].lenDm) + 499) / 500) { f.gradient.append(i == idx["2-3"]! && j == 0 ? -128 : 10) } }
        let ids = f.ids
        return (f, idx.mapValues { ids[$0] })
    }

    func horizon(_ f: Fixture, _ c: HorizonConfig, _ name: String = #function) throws -> Horizon {
        let p = tmpPath(name); try f.write(p)
        return Horizon(graph: try Graph(path: p), config: c)
    }
    static let t0 = Date(timeIntervalSince1970: 1_797_400_000)  // a Wednesday
    func fix(_ e: Int, _ off: Double, _ s: Double = 0) -> MatchedFix {
        MatchedFix(edge: e, edge_offset_m: off, speed_mps: 12, time: Self.t0.addingTimeInterval(s), accuracy_m: 5)
    }

    func testProfilesFromGraphAttributes() throws {
        let (f, e) = Self.fixture()
        let h = try horizon(f, HorizonConfig(ahead_m: 440, trailing_m: 100, sub_path_m: 300, min_probability: 0.01, max_depth: 1))
        _ = h.update(fix: fix(e["0-1"]!, 10))
        let p = try XCTUnwrap(h.store.mainPath), pr = p.profiles
        XCTAssertEqual(p.edges.map(\.edge), ["0-1", "1-2", "2-3", "3-4", "4-5"].map { e[$0]! })
        // speed limit: one spot per change; mph from the graph, limit_mps derived
        XCTAssertEqual(pr.speed_limit!.spots.map { [$0.at_m, Double($0.value!)] }, [[0, 35], [330, 25]])
        XCTAssertEqual(pr.speed_limit!.spots[0].unit, "mph"); XCTAssertEqual(pr.speed_limit!.spots[0].limit_mps, 15.6)
        XCTAssertEqual(pr.speed_limit!.spots[0].source, "maxspeed")
        // lanes and lane_change: added at the start of e12, ends at e23; the side street (another road) gives none
        XCTAssertEqual(pr.lanes!.spots.map { [$0.at_m, Double($0.count!)] }, [[0, 2], [110, 3], [220, 2]])
        XCTAssertEqual(pr.lane_change!.spots.map { [$0.change, "\($0.from)>\($0.to)", "\($0.at_m)"] }, [["added", "2>3", "110.0"], ["ends", "3>2", "220.0"]])
        XCTAssertNil(pr.lane_change!.spots[0].side)
        // junction at node 3: signals, lanes, lane indices; the side street is a right turn from the right lane
        let j3 = try XCTUnwrap(p.junctions.first { $0.node == 3 })
        XCTAssertEqual(j3.control, "traffic_signals")
        XCTAssertEqual(j3.approach_lanes, HorizonApproachLanes(lanes: [["through"], ["through", "right"]], starts_at_m: 220))
        XCTAssertEqual(j3.branches.first { $0.continuation }?.lane_indices, [0, 1])
        XCTAssertEqual(j3.branches.first { !$0.continuation }?.lane_indices, [1])
        let j4 = try XCTUnwrap(p.junctions.first { $0.node == 4 })
        XCTAssertEqual(j4.control, "none"); XCTAssertNil(j4.approach_lanes)  // FEATURES present, nothing facing e34
        XCTAssertEqual(j4.branches.compactMap(\.lane_indices), [])
        let side = try XCTUnwrap(h.store.paths[try XCTUnwrap(j3.branches.first { !$0.continuation }?.path_id)])
        XCTAssertEqual(side.junctions.first?.control, "stop")
        // road features and vehicle limits (merged over the two edges; no vehicle: blocks_vehicle unknown)
        XCTAssertEqual(pr.road_feature!.spots.map { [$0.type, $0.applies_to, "\($0.at_m)"] }, [["level_crossing", "all", "165.0"], ["traffic_signals", "all", "330.0"]])
        XCTAssertEqual(pr.road_feature!.spots[0].detail, "full")
        XCTAssertEqual(pr.restriction!.spots.count, 1)
        XCTAssertEqual(pr.restriction!.spots[0].type, "maxheight"); XCTAssertEqual(pr.restriction!.spots[0].value, 3.5)
        XCTAssertEqual(pr.restriction!.spots[0].at_m, 110); XCTAssertEqual(pr.restriction!.spots[0].length_m, 220); XCTAssertNil(pr.restriction!.spots[0].blocks_vehicle)
        // gradient (linear, one spot per 50 m step, null where unknown) and curvature (shape points only)
        XCTAssertEqual(pr.gradient!.spots.prefix(3).map { $0.gradient_pct }, [5, 5, 5])
        XCTAssertNil(pr.gradient!.spots.first { $0.at_m == 245 }!.gradient_pct)
        XCTAssertEqual(pr.curvature!.spots.filter { $0.curvature_1pm != 0 }.count, 5)
        XCTAssertEqual(pr.curvature!.spots.first { $0.curvature_1pm != 0 }!.curvature_1pm!, 0.02, accuracy: 0.0005)
        // curve: the five shape points of e45 are one right-hand curve of about 50 m radius; the path ends in it, so it is still open
        XCTAssertTrue(pr.curve!.spots.isEmpty); XCTAssertTrue((440..<550).contains(pr.curve!.to_m))
        for q in [pr.speed_limit!.to_m, pr.road!.to_m, pr.lanes!.to_m, pr.curvature!.to_m, pr.road_feature!.to_m] { XCTAssertEqual(q, p.end_m) }
    }

    /// Profiles follow `extend` and `trim`, and a replay of the JSON messages gives the same store. The curve that was open closes in the extend.
    func testExtendTrimAndReplay() throws {
        let (f, e) = Self.fixture()
        let h = try horizon(f, HorizonConfig(ahead_m: 440, trailing_m: 100, sub_path_m: 300, min_probability: 0.01, max_depth: 1))
        var replay = HorizonStore()
        func feed(_ x: MatchedFix) throws {
            for m in h.update(fix: x) { try replay.apply(try JSONDecoder().decode(HorizonMessage.self, from: try JSONEncoder().encode(m))) }
            XCTAssertEqual(replay.snapshot, h.store.snapshot); XCTAssertEqual(h.storeErrors, 0); XCTAssertEqual(h.store.invariantViolations(), [])
        }
        try feed(fix(e["0-1"]!, 10))
        let before = h.store.mainPath!.profiles.curve!.to_m
        try feed(fix(e["1-2"]!, 50, 5)); try feed(fix(e["2-3"]!, 50, 10)); try feed(fix(e["3-4"]!, 50, 15))
        let p = try XCTUnwrap(h.store.mainPath), pr = p.profiles
        XCTAssertEqual(pr.curve!.spots.count, 1)
        let c = pr.curve!.spots[0]
        XCTAssertGreaterThanOrEqual(c.at_m, before); XCTAssertEqual(c.direction, "right"); XCTAssertEqual(c.radius_m, 50, accuracy: 1)
        XCTAssertEqual(c.advisory_mps, (2 * c.radius_m).squareRoot(), accuracy: 0.1)  // 2 m/s2 lateral acceleration: about 10 m/s (22 mph)
        XCTAssertEqual(c.at_m, before)  // it starts where the open curve began
        XCTAssertTrue(c.length_m > 50 && c.span_end < 550)
        XCTAssertGreaterThan(p.start_m, 0)  // trimmed: step profiles keep the spot in force at the cut
        XCTAssertLessThanOrEqual(pr.speed_limit!.spots.first!.at_m, p.start_m); XCTAssertLessThanOrEqual(pr.lanes!.spots.first!.at_m, p.start_m)
        XCTAssertTrue(pr.road_feature!.spots.allSatisfy { $0.at_m >= p.start_m }); XCTAssertEqual(pr.curve!.to_m, p.end_m)
    }

    /// A conditional speed limit (maxspeed:conditional, route.md "Speed limits") that starts or ends is sent as a profile `update`.
    func testConditionalSpeedLimitUpdate() throws {
        var f = Fixture(); f.minor = 3
        f.nodes = [(36.000, -78.900), (36.001, -78.900), (36.002, -78.900)]
        f.attrs.append(attrRecord(condFirst: 0, condCount: 1))
        var c = condRecord(key: 7, value: 40, weekMask: 0); c[20] = 1  // 40 km/h = 25 mph, Monday to Friday
        f.conds = [c]; f.weekMasks = [weekdayMask(0, 96)]
        f.edges = [FxEdge(u: 0, v: 1, w: 11000, lenDm: 1100, flags: 0x80 | 0x800 | 0x200, name: "A", attr: 1, way: 1, speedKmh: 56),
                   FxEdge(u: 1, v: 2, w: 11000, lenDm: 1100, flags: 0x80 | 0x800, name: "A", way: 2, speedKmh: 56)]
        let h = try horizon(f, HorizonConfig(ahead_m: 150, trailing_m: 100, sub_path_m: 100, min_probability: 0.1, max_depth: 1))
        _ = h.update(fix: fix(0, 10))
        var spots = try XCTUnwrap(h.store.mainPath?.profiles.speed_limit?.spots)
        XCTAssertEqual(spots.map { $0.value! }, [25, 35]); XCTAssertEqual(spots.map(\.at_m), [0, 110])  // Wednesday: the condition holds
        XCTAssertEqual(spots[0].source, "maxspeed:conditional"); XCTAssertEqual(spots[0].conditions.first?.value, 25)
        XCTAssertEqual(spots[0].conditions.first?.active, true)
        let msgs = h.update(fix: fix(0, 40, 3 * 86400))  // Saturday
        guard case .update(let u)? = msgs.last?.body else { return XCTFail("no update: \(msgs.map(\.type))") }
        XCTAssertEqual(u.profile, "speed_limit"); XCTAssertEqual(u.from_m, 0); XCTAssertEqual(u.to_m, 110)
        spots = h.store.mainPath!.profiles.speed_limit!.spots
        XCTAssertEqual(spots.map { $0.value! }, [35, 35]); XCTAssertEqual(spots[0].source, "maxspeed"); XCTAssertEqual(spots[0].conditions.first?.active, false)
        XCTAssertEqual(h.update(fix: fix(0, 60, 3 * 86400 + 1)).map(\.type), ["position"])  // nothing changed: no update
        XCTAssertEqual(h.storeErrors, 0)
    }

    /// A vehicle that is taller than a limit is blocked by it.
    func testRestrictionBlocksVehicle() throws {
        let (f, e) = Self.fixture()
        let h = try horizon(f, HorizonConfig(ahead_m: 300, trailing_m: 100, sub_path_m: 100, min_probability: 0.5, max_depth: 1))
        h.vehicle = Vehicle(height_m: 4.0, weight_kg: 5000)
        _ = h.update(fix: fix(e["0-1"]!, 10))
        XCTAssertEqual(h.store.mainPath?.profiles.restriction?.spots.map(\.blocks_vehicle), [true])
        h.vehicle = Vehicle(height_m: 3.0)
        _ = h.update(fix: fix(e["0-1"]!, 20))  // the horizon is rebuilt only on a reset; a new vehicle shows from the next build
        _ = h.setRoute(nil)
        XCTAssertEqual(h.store.mainPath?.profiles.restriction?.spots.map(\.blocks_vehicle), [false])
    }
}

/// Real North Carolina graph with curvature and gradient (data/lb044, git-ignored; graph v1.3); skipped when absent.
final class HorizonProfileNCTests: XCTestCase {
    func graph() throws -> Graph {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let path = ProcessInfo.processInfo.environment["LB_NC_GRAPH_V13"] ?? root.appendingPathComponent("data/lb044/north-carolina.graph").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no NC graph at \(path)")
        return try Graph(path: path)
    }
    func fix(_ e: Int, _ off: Double) -> MatchedFix {
        MatchedFix(edge: e, edge_offset_m: off, heading_deg: 357, speed_mps: 15.2, time: Date(timeIntervalSince1970: 1_797_340_000), lat: 36.03212, lon: -78.905532, accuracy_m: 5, match_confidence: 0.97)
    }

    /// horizon.md "Worked example": North Duke Street at Stadium Drive. The JSON in the doc is the provider's output on this graph.
    func testWorkedExampleNC() throws {
        let g = try graph()
        let e = try XCTUnwrap((0..<g.edgeCount).first { g.wayId($0) == 42288490 && g.nodeOsmId(g.target($0)) == 170587535 })
        XCTAssertEqual(e, 2935319)
        let h = Horizon(graph: g, config: HorizonConfig(ahead_m: 250, trailing_m: 100, sub_path_m: 60, min_probability: 0.05, max_depth: 1))
        _ = h.update(fix: fix(e, 95.2))
        XCTAssertEqual(h.storeErrors, 0); XCTAssertEqual(h.store.invariantViolations(), [])
        if let out = ProcessInfo.processInfo.environment["LB_DUMP"] {
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys, .prettyPrinted]
            try enc.encode(h.store.snapshot).write(to: URL(fileURLWithPath: out))
        }
        let doc = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../../docs/interfaces/horizon.md"), encoding: .utf8)
        let start = try XCTUnwrap(doc.range(of: "The example is a snapshot")), open = try XCTUnwrap(doc.range(of: "```json\n", range: start.upperBound..<doc.endIndex))
        let close = try XCTUnwrap(doc.range(of: "\n```", range: open.upperBound..<doc.endIndex))
        let shown = try JSONDecoder().decode(HorizonSnapshot.self, from: Data(doc[open.upperBound..<close.lowerBound].utf8))
        XCTAssertEqual(shown, h.store.snapshot)
    }

    /// LB-044's spot check C1 (results/m5/LB-044.md): the loop ramp of OSM way 533252550 turns right at a radius of 64 to 67 m.
    func testLoopRampCurve() throws {
        let g = try graph()
        let ramp = (0..<g.edgeCount).filter { g.wayId($0) == 533252550 }
        let first = try XCTUnwrap(ramp.first { e in !ramp.contains { g.target($0) == g.source(e) } })
        let h = Horizon(graph: g, config: HorizonConfig(ahead_m: 300, trailing_m: 100, sub_path_m: 100, min_probability: 0.5, max_depth: 1))
        _ = h.update(fix: fix(first, 0))
        let curve = try XCTUnwrap(h.store.mainPath?.profiles.curve?.spots.first)
        XCTAssertEqual(curve.direction, "right")
        XCTAssertEqual(curve.radius_m, 64.5, accuracy: 4)  // the smallest radius of the run, as read in LB-044
        XCTAssertEqual(curve.advisory_mps, (2 * curve.radius_m).squareRoot(), accuracy: 0.1)  // about 11 m/s, 25 mph
        XCTAssertGreaterThan(curve.length_m, 150)
    }
}
