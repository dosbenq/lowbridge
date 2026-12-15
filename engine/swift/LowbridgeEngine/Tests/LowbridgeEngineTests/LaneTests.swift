import Foundation
import XCTest
@testable import LowbridgeEngine

/// LB-029. Fixture: Main St northbound (way 10) into a junction with roads north (straight), west (left) and east (right).
final class LaneTests: XCTestCase {
    let T: UInt16 = 1, L: UInt16 = 2, R: UInt16 = 16, SR: UInt16 = 32, MTL: UInt16 = 256, N: UInt16 = 1024

    func junction(_ lanes: [UInt16], northWay: UInt64 = 11, northDm: UInt32 = 1000) -> Fixture {
        var f = Fixture()
        f.nodes = [(35.900, -78.900), (35.901, -78.900), (35.902, -78.900), (35.901, -78.901), (35.901, -78.899)]
        f.lanes = lanes
        if !lanes.isEmpty { f.attrs.append(attrRecord(turnLanes: (0, UInt8(lanes.count)))) }
        for (v, name, way) in [(1, "Main St", UInt64(10)), (2, "North St", northWay), (3, "West St", 12), (4, "East St", 13)] {
            var e = FxEdge(u: v == 1 ? 0 : 1, v: v, w: 10_000, flags: 1 << 10, roadClass: 4, name: name)
            e.way = way; e.attr = v == 1 && !lanes.isEmpty ? 1 : 0
            if v == 2 { e.lenDm = northDm }
            f.edges.append(e)
        }
        return f
    }

    func lanes(_ f: Fixture, to d: (Double, Double), _ name: String = #function) throws -> LaneGuidance? {
        let p = tmpPath(name); try f.write(p)
        let r = try XCTUnwrap(try Engine(graphPath: p).route(RouteRequest(origin: Coordinate(lat: 35.9003, lon: -78.900),
                                                                       destination: Coordinate(lat: d.0, lon: d.1))).route)
        XCTAssertEqual(r.maneuvers.count, 3, "\(r.maneuvers.map(\.instruction))")
        XCTAssertNil(r.maneuvers[0].lane_guidance); XCTAssertNil(r.maneuvers[2].lane_guidance)
        return r.maneuvers[1].lane_guidance
    }
    let north = (35.9015, -78.900), west = (35.901, -78.9005), east = (35.901, -78.8995)
    func valid(_ g: LaneGuidance?) -> [String] { g?.lanes.map { $0.active_indication ?? "-" } ?? [] }

    func testSharedLaneRightLeftAndThrough() throws {
        let f = junction([L, T, T | R])
        let right = try lanes(f, to: east)
        XCTAssertEqual(valid(right), ["-", "-", "right"])
        XCTAssertEqual(right?.lanes.map(\.indications), [["left"], ["through"], ["through", "right"]])
        XCTAssertEqual(right?.lanes.map(\.preferred), [false, false, true])
        XCTAssertEqual(right?.starts_at_m, 70.0)  // 100 m edge, origin 30 m along
        XCTAssertEqual(valid(try lanes(f, to: north)), ["-", "through", "through"])
        XCTAssertEqual(valid(try lanes(f, to: west)), ["left", "-", "-"])
    }

    func testNoneMergeAndSlight() throws {
        XCTAssertEqual(valid(try lanes(junction([L, N]), to: north)), ["-", "none"])
        XCTAssertNil(try lanes(junction([L, N]), to: east), "an unmarked lane is not guessed to turn right")
        XCTAssertEqual(valid(try lanes(junction([L, T, MTL]), to: north)), ["-", "through", "-"])
        XCTAssertEqual(valid(try lanes(junction([T, SR]), to: east)), ["-", "slight_right"], "right falls back to slight_right")
        XCTAssertEqual(valid(try lanes(junction([T, R | SR]), to: east)), ["-", "right"])
    }

    func testMissingOrUnusableData() throws {
        XCTAssertNil(try lanes(junction([]), to: east))
        XCTAssertNil(try lanes(junction([L, T, 0x8000]), to: east), "unknown value")
        XCTAssertNil(try lanes(junction([L, T, T | R], northWay: 10), to: east), "way goes on: lanes are for a later junction")
        XCTAssertEqual(valid(try lanes(junction([L, T, T | R], northWay: 10, northDm: 200), to: east)), ["-", "-", "right"],
                       "way ends 20 m on")
    }

    func testTiers() {
        XCTAssertNil(laneTiers("depart", "straight")); XCTAssertNil(laneTiers("roundabout", "right"))
        XCTAssertEqual(laneTiers("u_turn", "uturn"), [["reverse"]])
        XCTAssertNil(laneTiers("on_ramp", "straight"), "a ramp is never the through lanes")
        XCTAssertEqual(laneTiers("turn", "sharp_left"), [["sharp_left"], ["left"]])
        XCTAssertEqual(laneTiers("merge", "slight_left")?.first?.contains("merge_to_left"), true)
    }

    func testJSONShape() throws {
        let g = LaneGuidance(lanes: [.init(indications: ["left"], valid: false, preferred: false, active_indication: nil)], starts_at_m: 12)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(g)) as? [String: Any])
        XCTAssertEqual(o["source"] as? String, "osm_turn_lanes")
        let lane = try XCTUnwrap((o["lanes"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(lane.keys), ["indications", "valid", "preferred", "active_indication"])
        XCTAssertTrue(lane["active_indication"] is NSNull)
    }

    /// Junctions on the real graph (data/lb026, git-ignored). Expectations: results/m3/LB-029.md.
    func testTriangleJunctions() throws {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let path = ProcessInfo.processInfo.environment["LB_NC_GRAPH_V11"] ?? root.appendingPathComponent("data/lb026/north-carolina.graph").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no v1.1 NC graph at \(path)")
        let e = try Engine(graphPath: path)
        let cases: [(String, (Double, Double), (Double, Double), [String])] = [
            ("Fordham right", (35.9218487, -79.0256231), (35.9207811, -79.0260157), ["-", "-", "right"]),
            ("Fordham left", (35.9218487, -79.0256231), (35.9207476, -79.0256626), ["left", "-", "-"]),
            ("Duke", (36.0234261, -78.9055145), (36.033452, -78.905486), ["-", "right"]),
            ("Dartmouth", (35.8389593, -78.6393653), (35.8380943, -78.641575), ["left", "left", "-", "-"]),
            ("I-40 exit", (35.834297, -78.769471), (35.8326145, -78.7662166), ["-", "-", "-", "slight_right"]),
            ("Apex Hwy", (35.8446752, -78.8897733), (35.845841, -78.887984), ["-", "-", "-", "-", "right"]),
            ("Eubanks", (35.9688015, -79.061476), (35.969203, -79.0611497), ["left", "left", "-"]),
        ]
        for (name, o, d, want) in cases {
            let r = e.route(RouteRequest(origin: Coordinate(lat: o.0, lon: o.1), destination: Coordinate(lat: d.0, lon: d.1)))
            XCTAssertEqual(valid(r.route?.maneuvers[1].lane_guidance), want, name)
        }
    }
}
