import Foundation
import XCTest
@testable import LowbridgeEngine

/// LB-066. Fixture: a one-way motorway heading north, 3 lanes for 600 m, then 4 for the last 400 m before an exit ramp
/// that leaves to the right at 10 degrees (1 lane); the motorway goes on north with 3 lanes.
final class LaneCorridorTests: XCTestCase {
    let N: UInt16 = 1024, SR: UInt16 = 32, L: UInt16 = 2, T: UInt16 = 1, R: UInt16 = 16
    let lat0 = 35.900, lon0 = -78.900, ky = 110_574.0
    var kx: Double { 111_320 * cos(lat0 * .pi / 180) }
    func lat(_ m: Double) -> Double { lat0 + m / ky }

    func freeway(turnLanes: [UInt16]?, lanes: UInt8 = 4) -> Fixture {
        var f = Fixture()
        let rad = 10 * Double.pi / 180
        f.nodes = [(lat0, lon0), (lat(600), lon0), (lat(1000), lon0), (lat(1400), lon0),
                   (lat(1000 + 400 * cos(rad)), lon0 + 400 * sin(rad) / kx)]
        f.attrs.append(attrRecord(lanes: 3))                                                   // 1: upstream
        if let tl = turnLanes { f.lanes = tl; f.attrs.append(attrRecord(lanes: lanes, turnLanes: (0, UInt8(tl.count)))) }
        else { f.attrs.append(attrRecord(lanes: lanes)) }                                       // 2: the last 400 m
        f.attrs.append(attrRecord(lanes: 1))                                                   // 3: ramp
        let oneway: UInt16 = 1 << 10
        for (u, v, len, way, attr, link) in [(0, 1, 6000, 1, 1, false), (1, 2, 4000, 2, 2, false), (2, 3, 4000, 3, 1, false), (2, 4, 4000, 4, 3, true)] {
            var e = FxEdge(u: u, v: v, w: UInt32(len) * 40, lenDm: UInt32(len), flags: oneway | (link ? EdgeFlag.link : 0), roadClass: 0,
                           name: link ? "" : "Test Fwy", ref: link ? "" : "I 99")
            e.way = UInt64(way); e.attr = UInt32(attr)
            f.edges.append(e)
        }
        return f
    }

    func route(_ f: Fixture, to d: (Double, Double), corridors: Bool = true, _ name: String = #function) throws -> Route {
        let p = tmpPath(name); try f.write(p)
        var req = RouteRequest(origin: Coordinate(lat: lat(30), lon: lon0), destination: Coordinate(lat: d.0, lon: d.1))
        req.options = RouteOptions(); req.options?.lane_corridors = corridors
        return try XCTUnwrap(try Engine(graphPath: p).route(req).route)
    }
    var rampEnd: (Double, Double) { (lat(1000 + 390 * cos(0.1745)), lon0 + 390 * sin(0.1745) / kx) }

    /// x (metres east of the motorway's way) of a lane centreline at `m` metres north of node 0, by interpolation.
    func x(_ lane: CorridorLane?, at m: Double) -> Double? {
        guard let c = lane?.centerline else { return nil }
        let y = lat(m)
        for (a, b) in zip(c, c.dropFirst()) where (a[1] - y) * (b[1] - y) <= 0 && a[1] != b[1] {
            let t = (y - a[1]) / (b[1] - a[1])
            return ((a[0] + t * (b[0] - a[0])) - lon0) * kx
        }
        return nil
    }
    func lane(_ c: LaneCorridor, _ branch: String, _ i: Int, at m: Double) -> CorridorLane? {
        c.lanes.first { $0.branch == branch && $0.index == i && x($0, at: m) != nil }
    }

    func testExitWithTurnLanes() throws {
        let r = try route(freeway(turnLanes: [N, N, N, SR]), to: rampEnd)
        XCTAssertEqual(r.maneuvers.map(\.type), ["depart", "off_ramp", "arrive"])
        let c = try XCTUnwrap(r.lane_corridors?.first)
        XCTAssertEqual(r.lane_corridors?.count, 1)
        XCTAssertEqual([c.kind, c.level], ["exit", "full"])
        XCTAssertEqual(c.maneuver_index, 1); XCTAssertEqual(c.target_lanes, [3])
        XCTAssertEqual(c.approach_m, 970, accuracy: 1)
        XCTAssertEqual(c.after_m, 300, accuracy: 1, "300 m past the split")
        // Four lanes centred on the way 50 m before the split; three upstream; the exit lane appears on the right.
        for (i, want) in [-5.4, -1.8, 1.8, 5.4].enumerated() {
            XCTAssertEqual(try XCTUnwrap(x(lane(c, "approach", i, at: 950), at: 950)), want, accuracy: 0.05, "lane \(i) at 950 m")
        }
        for (i, want) in [-3.6, 0, 3.6].enumerated() {
            XCTAssertEqual(try XCTUnwrap(x(lane(c, "approach", i, at: 300), at: 300)), want, accuracy: 0.05, "lane \(i) at 300 m")
        }
        XCTAssertNil(lane(c, "approach", 3, at: 300), "the exit lane starts at the lane gain")
        XCTAssertEqual(c.lanes.filter { $0.target }.map(\.branch).sorted(), ["approach", "route"])
        // After the split: the ramp lane leaves from the exit lane's position and ends on the ramp way; the motorway's
        // three lanes end centred on its way.
        let ramp = try XCTUnwrap(c.lanes.first { $0.branch == "route" })
        let first = try XCTUnwrap(ramp.centerline.first), lastPt = try XCTUnwrap(ramp.centerline.last)
        XCTAssertEqual((first[0] - lon0) * kx, 5.4, accuracy: 0.1)
        let rampWayX = 300 * sin(0.1745)
        XCTAssertEqual((lastPt[0] - lon0) * kx, rampWayX, accuracy: 0.3)
        for (i, want) in [-3.6, 0, 3.6].enumerated() {
            XCTAssertEqual(try XCTUnwrap(x(lane(c, "other", i, at: 1250), at: 1250)), want, accuracy: 0.05, "motorway lane \(i) after the split")
        }
        // Gore between the branches, right of the motorway and left of the ramp; split line before it.
        let gore = try XCTUnwrap(c.gore)
        XCTAssertGreaterThan(gore.nose[1], lat(1000)); XCTAssertGreaterThan((gore.nose[0] - lon0) * kx, 5.4)
        let types = Set(c.markings.map(\.type))
        XCTAssertTrue(types.isSuperset(of: ["edge", "lane_line", "split_line", "gore_edge"]), "\(types)")
        XCTAssertFalse(types.contains("lane_end")); XCTAssertFalse(types.contains("stop_line"))
        XCTAssertEqual(c.markings.filter { $0.type == "edge" && $0.color == "yellow" }.count, 2, "motorway left edges")
        // Arrows only on the tagged 400 m, the exit lane's marked as the target.
        XCTAssertFalse(c.arrows.isEmpty)
        XCTAssertTrue(c.arrows.allSatisfy { $0.distance_before_m <= 401 })
        XCTAssertEqual(Set(c.arrows.filter(\.target).map(\.lane)), [3])
        XCTAssertTrue(c.arrows.filter(\.target).allSatisfy { $0.active_indication == "slight_right" && abs($0.bearing_deg) < 1 })
        XCTAssertEqual(c.osm_way_ids, [1, 2, 3, 4])
    }

    func testCountOnlyAndMissingData() throws {
        let c = try XCTUnwrap(try route(freeway(turnLanes: nil), to: rampEnd).lane_corridors?.first)
        XCTAssertEqual([c.kind, c.level], ["exit", "count_only"])
        XCTAssertEqual(c.target_lanes, [3], "the ramp's one lane, on its side")
        XCTAssertTrue(c.arrows.isEmpty)
        XCTAssertNotNil(c.gore)
        XCTAssertEqual(try route(freeway(turnLanes: nil, lanes: 0), to: rampEnd).lane_corridors?.count, 0, "no lane count: no corridor")
        let off = try route(freeway(turnLanes: [N, N, N, SR]), to: rampEnd, corridors: false)
        XCTAssertNil(off.lane_corridors, "opt-in")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(off)) as? [String: Any])
        XCTAssertNil(json["lane_corridors"], "the default response is unchanged")
    }

    func testStayingOnTheMotorwayIsNoCorridor() throws {
        let r = try route(freeway(turnLanes: [N, N, N, SR]), to: (lat(1390), lon0))
        XCTAssertEqual(r.maneuvers.map(\.type), ["depart", "arrive"])
        XCTAssertEqual(r.lane_corridors?.count, 0)
    }

    /// A two-way street (3 lanes north, 2 south) turning right with turn:lanes: this direction's lanes sit right of the way.
    func testTwoWayTurn() throws {
        var f = Fixture()
        f.nodes = [(lat0, lon0), (lat(200), lon0), (lat(300), lon0), (lat(200), lon0 + 100 / kx), (lat(200), lon0 - 100 / kx)]
        f.lanes = [L, T, T | R]
        f.attrs.append(attrRecord(lanes: 3, turnLanes: (0, 3)))  // 1: north
        f.attrs.append(attrRecord(lanes: 2))                     // 2: south
        let (n, s) = f.road(0, 1, 2000, name: "Main St")
        f.edges[n].attr = 1; f.edges[s].attr = 2; f.edges[n].way = 10; f.edges[s].way = 10
        f.edges[n].roadClass = 3; f.edges[s].roadClass = 3
        for (v, name) in [(2, "Main St"), (3, "East St"), (4, "West St")] {
            let (a, b) = f.road(1, v, 1000, name: name)
            f.edges[a].way = UInt64(10 + v); f.edges[b].way = UInt64(10 + v)
        }
        let p = tmpPath(#function); try f.write(p)
        var req = RouteRequest(origin: Coordinate(lat: lat(10), lon: lon0), destination: Coordinate(lat: lat(200), lon: lon0 + 80 / kx))
        req.options = RouteOptions(); req.options?.lane_corridors = true
        let r = try XCTUnwrap(try Engine(graphPath: p).route(req).route)
        XCTAssertEqual(r.maneuvers[1].instruction, "Turn right onto East St")
        let c = try XCTUnwrap(r.lane_corridors?.first)
        XCTAssertEqual([c.kind, c.level], ["turn", "full"]); XCTAssertEqual(c.target_lanes, [2])
        XCTAssertNil(c.gore); XCTAssertEqual(c.after_m, 0)
        for (i, want) in [0.0, 3.6, 7.2].enumerated() {  // left edge at (2 - 3) / 2 lanes = -1.8 m
            XCTAssertEqual(try XCTUnwrap(x(lane(c, "approach", i, at: 100), at: 100)), want, accuracy: 0.05)
        }
        let stop = try XCTUnwrap(c.markings.first { $0.type == "stop_line" })
        let setback = 3.6 * 2 / 2 + 2  // widest crossing street: lanes unknown, counted as 2 -> 5.6 m
        XCTAssertEqual((lat(200) - stop.line[0][1]) * ky, setback, accuracy: 0.2)
        XCTAssertEqual(c.markings.first { $0.type == "edge" }?.color, "yellow", "a two-way road's centre line")
        XCTAssertEqual(Set(c.arrows.filter(\.target).compactMap(\.active_indication)), ["right"])
    }

    /// 2 lanes each way plus a centre turn lane (`lanes=5`, `lanes:both_ways=1`): the way is the middle of the centre lane,
    /// so this direction's left edge is half a lane (1.8 m) right of the way.
    func testTwoWayWithCentreTurnLane() throws {
        var f = Fixture()
        f.nodes = [(lat0, lon0), (lat(200), lon0), (lat(300), lon0), (lat(200), lon0 + 100 / kx), (lat(200), lon0 - 100 / kx)]
        f.lanes = [T, T | R]
        f.attrs.append(attrRecord(lanes: 2, turnLanes: (0, 2), bothWays: 1))  // 1: north
        f.attrs.append(attrRecord(lanes: 2, bothWays: 1))                     // 2: south
        let (n, s) = f.road(0, 1, 2000, name: "Main St")
        f.edges[n].attr = 1; f.edges[s].attr = 2; f.edges[n].way = 10; f.edges[s].way = 10
        f.edges[n].roadClass = 3; f.edges[s].roadClass = 3
        for (v, name) in [(2, "Main St"), (3, "East St"), (4, "West St")] {
            let (a, b) = f.road(1, v, 1000, name: name)
            f.edges[a].way = UInt64(10 + v); f.edges[b].way = UInt64(10 + v)
        }
        let p = tmpPath(#function); try f.write(p)
        var req = RouteRequest(origin: Coordinate(lat: lat(10), lon: lon0), destination: Coordinate(lat: lat(200), lon: lon0 + 80 / kx))
        req.options = RouteOptions(); req.options?.lane_corridors = true
        let r = try XCTUnwrap(try Engine(graphPath: p).route(req).route)
        let c = try XCTUnwrap(r.lane_corridors?.first)
        for (i, want) in [3.6, 7.2].enumerated() {  // lane centres: left edge at 1.8 m
            XCTAssertEqual(try XCTUnwrap(x(lane(c, "approach", i, at: 100), at: 100)), want, accuracy: 0.05)
        }
    }

    /// With a stop, each leg's corridors are re-indexed into the joined maneuver list.
    func testWaypointLegs() throws {
        let p = tmpPath(#function); try freeway(turnLanes: [N, N, N, SR]).write(p)
        var req = RouteRequest(origin: Coordinate(lat: lat(30), lon: lon0), destination: Coordinate(lat: rampEnd.0, lon: rampEnd.1))
        req.waypoints = [Coordinate(lat: lat(300), lon: lon0)]
        req.options = RouteOptions(); req.options?.lane_corridors = true
        let r = try XCTUnwrap(try Engine(graphPath: p).route(req).route)
        let c = try XCTUnwrap(r.lane_corridors?.first); XCTAssertEqual(r.lane_corridors?.count, 1)
        XCTAssertEqual(r.maneuvers[c.maneuver_index].type, "off_ramp")
        XCTAssertEqual(c.approach_m, 700, accuracy: 1, "the second leg starts at the stop")
    }

    /// Two exit lanes, and a right turn at the end of the ramp: the LB-067 lookahead prefers the right one, and the
    /// corridor's targets follow it (the left exit lane still feeds the ramp).
    func testPreferredLanesAreTheTargets() throws {
        var f = freeway(turnLanes: [N, N, SR, SR])
        let end = f.nodes[4]
        f.nodes += [(end.0, end.1 + 200 / kx), (end.0, end.1 - 200 / kx)]
        f.lanes += [L, R]
        f.attrs[3] = attrRecord(lanes: 2, turnLanes: (4, 2))
        for (v, name) in [(5, "East St"), (6, "West St")] {
            let (a, b) = f.road(4, v, 2000, name: name); f.edges[a].way = UInt64(v + 10); f.edges[b].way = UInt64(v + 10)
        }
        let r = try route(f, to: (end.0, end.1 + 150 / kx))
        XCTAssertEqual(r.maneuvers.map(\.type), ["depart", "off_ramp", "turn", "arrive"])
        let c = try XCTUnwrap(r.lane_corridors?.first { $0.maneuver_index == 1 })
        XCTAssertEqual(r.maneuvers[1].lane_guidance?.lanes.map(\.valid), [false, false, true, true])
        XCTAssertEqual(c.target_lanes, [3])
        XCTAssertEqual(c.target_lanes, r.lane_moments?.first { $0.maneuver_index == 1 }?.target_lanes)
        XCTAssertEqual(c.lanes.filter { $0.branch == "route" }.count, 2, "both exit lanes go onto the 2-lane ramp")
        XCTAssertEqual(Set(c.arrows.filter(\.target).map(\.lane)), [3])
        XCTAssertNotNil(r.lane_corridors?.first { $0.maneuver_index == 2 && $0.kind == "turn" }, "the ramp's turn has its own corridor")
    }

    func testStationsAndBearing() {
        let s = Stations([P2(0, 0), P2(0, 100), P2(100, 100)], from: 0, to: 200, step: 10)
        XCTAssertEqual(s.count, 21)
        XCTAssertEqual(s.bearing(2), 0); XCTAssertEqual(s.bearing(18), 90)
        XCTAssertEqual(s.n[2].x, 1, accuracy: 1e-9, "right of north is east")
    }

    /// LB-029 junctions plus a freeway exit and a fork on the real graph (git-ignored). The OSM overlay check is
    /// scripts/m8/lb066_render.py; results in results/m8/LB-066.md.
    func testTriangleCorridors() throws {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let path = ProcessInfo.processInfo.environment["LB_NC_GRAPH"] ?? root.appendingPathComponent("data/m5/north-carolina.graph").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no NC graph at \(path)")
        let e = try Engine(graphPath: path)
        let cases: [(String, (Double, Double), (Double, Double), String, [Int], Bool)] = [
            ("Cleland", (35.9218487, -79.0256231), (35.9207811, -79.0260157), "turn", [2], false),
            ("Stadium", (36.0234261, -78.9055145), (36.033452, -78.905486), "turn", [1], false),
            ("Six Forks", (35.8389593, -78.6393653), (35.8380943, -78.641575), "turn", [0, 1], false),
            ("exit 287", (35.834297, -78.769471), (35.8326145, -78.7662166), "exit", [3], true),
            ("O'Kelly", (35.8446752, -78.8897733), (35.845841, -78.887984), "turn", [4], false),
            ("NC-86", (35.9688015, -79.061476), (35.969203, -79.0611497), "turn", [0, 1], false),
            ("Keep left for I-85", (36.085, -79.215), (36.02, -78.93), "fork", [0, 1, 2], true),
        ]
        for (needle, o, d, kind, target, gore) in cases {
            var req = RouteRequest(origin: Coordinate(lat: o.0, lon: o.1), destination: Coordinate(lat: d.0, lon: d.1))
            req.options = RouteOptions(); req.options?.lane_corridors = true
            let r = try XCTUnwrap(e.route(req).route, needle)
            let c = try XCTUnwrap(r.lane_corridors?.first { r.maneuvers[$0.maneuver_index].instruction.contains(needle) }, needle)
            XCTAssertEqual(c.kind, kind, needle); XCTAssertEqual(c.target_lanes, target, needle); XCTAssertEqual(c.gore != nil, gore, needle)
            XCTAssertEqual(Set(c.lanes.filter { $0.branch == "approach" }.map(\.index)).isSuperset(of: Set(0..<(r.maneuvers[c.maneuver_index].lane_guidance?.lanes.count ?? 0))), true, needle)
        }
    }
}
