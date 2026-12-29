import Foundation
import XCTest
@testable import LowbridgeEngine

/// LB-067: preferred lanes from the next maneuver, lane moments, the 80% rule.
final class LaneMomentTests: XCTestCase {
    typealias L = LaneGuidance.Lane
    func lane(_ ind: [String], _ act: String? = nil) -> L { L(indications: ind, valid: act != nil, preferred: act != nil, active_indication: act) }
    func man(_ type: String, _ mod: String?, before: Double, dist: Double, exit: String = "", road: String = "", lanes: [L]?, start: Double = 0) -> Maneuver {
        Maneuver(type: type, modifier: mod, location: Coordinate(lat: 35.9, lon: -78.9), geometry_index: 0, bearing_before_deg: 0, bearing_after_deg: 0,
                 distance_m: dist, duration_s: 0, street_name: "", ref: "", destination: "", destination_ref: "", exit_ref: exit, instruction: "",
                 road: road, distance_before_m: before, lane_guidance: lanes.map { LaneGuidance(lanes: $0, starts_at_m: start) })
    }
    let none = ["none"]
    var exit4A: [L] { [lane(none), lane(none), lane(none), lane(["through", "slight_right"], "slight_right")] }

    func testExitSaysRightLaneFromHalfMile() {
        let mans = [man("depart", nil, before: 0, dist: 3000, lanes: nil),
                    man("off_ramp", "slight_right", before: 3000, dist: 900, exit: "4A", road: "I-885 N", lanes: exit4A, start: 1200),
                    man("arrive", nil, before: 900, dist: 0, lanes: nil)]
        let m = laneMoments(mans)
        XCTAssertEqual(m.count, 1)
        XCTAssertEqual(m[0].phrase, "right lane from 0.5 mi")
        XCTAssertEqual([m[0].maneuver_index, m[0].kind, m[0].side, m[0].exit_ref], [1, "exit", "right", "4A"] as [AnyHashable])
        XCTAssertEqual(m[0].target_lanes, [3]); XCTAssertEqual(m[0].start_before_m, 810)
        XCTAssertFalse(m[0].chained_to_previous)
    }

    /// Exit 4A, then 300 m later a fork whose left branch the route takes (lane 0 of 2 on the ramp).
    func backToBack() -> [Maneuver] {
        let ramp = [lane(["slight_left"], "slight_left"), lane(["slight_right"])]
        var a = exit4A; a[2].valid = true; a[2].preferred = true; a[2].active_indication = "slight_right"  // lanes 3 and 4 both exit
        return [man("depart", nil, before: 0, dist: 3000, lanes: nil),
                man("off_ramp", "slight_right", before: 3000, dist: 300, exit: "4A", lanes: a, start: 1200),
                man("fork", "slight_left", before: 300, dist: 2000, road: "I-40 W", lanes: ramp, start: 300),
                man("arrive", nil, before: 2000, dist: 0, lanes: nil)]
    }

    func testBackToBackLookaheadAndCarryBack() {
        var mans = backToBack()
        XCTAssertEqual(mans[1].lane_guidance!.lanes.map(\.preferred), [false, false, true, true])
        applyLaneLookahead(&mans)
        // The fork needs the left side of the ramp: of the two lanes that can exit, the left one sets it up.
        XCTAssertEqual(mans[1].lane_guidance!.lanes.map(\.preferred), [false, false, true, false])
        XCTAssertEqual(mans[1].lane_guidance!.lanes.map(\.valid), [false, false, true, true], "valid is unchanged")
        let m = laneMoments(mans)
        XCTAssertEqual(m.map(\.phrase), ["second lane from the right from 0.5 mi", "left lane from 1000 ft"])
        XCTAssertEqual(m.map(\.chained_to_previous), [false, true])
        XCTAssertEqual(m[1].start_before_m, 300, "the stretch ends where the previous maneuver is")
        XCTAssertEqual(m.map(\.kind), ["exit", "fork"])
    }

    func testNoLookaheadWhenFarOrNoData() {
        var far = backToBack(); far[1].distance_m = 2000; far[2].distance_before_m = 2000
        applyLaneLookahead(&far)
        XCTAssertEqual(far[1].lane_guidance!.lanes.map(\.preferred), [false, false, true, true])
        var nodata = backToBack(); nodata[2].lane_guidance = nil
        applyLaneLookahead(&nodata)
        // 1.17: with no lanes on the fork, the side it takes still picks the lane when it comes this soon
        XCTAssertEqual(nodata[1].lane_guidance!.lanes.map(\.preferred), [false, false, true, false])
        var later = backToBack(); later[2].lane_guidance = nil; later[1].distance_m = 500
        applyLaneLookahead(&later)
        XCTAssertEqual(later[1].lane_guidance!.lanes.map(\.preferred), [false, false, true, true])
        XCTAssertEqual(laneMoments(nodata).count, 1, "a maneuver with no lane data has no moment")
    }

    func testAnySideKeepsAllValid() {
        let g = LaneGuidance(lanes: [lane(["through"], "through"), lane(["through"], "through"), lane(["right"])], starts_at_m: 0)
        XCTAssertEqual(laneSideNeeded(g), "left")
        XCTAssertEqual(laneSideNeeded(LaneGuidance(lanes: [lane(["left"]), lane(["through"], "through"), lane(["right"])], starts_at_m: 0)), "any")
        XCTAssertEqual(laneSideNeeded(LaneGuidance(lanes: [lane(["through"], "through"), lane(["through"], "through")], starts_at_m: 0)), "any")
    }

    func testPhrases() {
        XCTAssertEqual(lanePhrase([0], of: 3), "left lane")
        XCTAssertEqual(lanePhrase([1], of: 3), "middle lane")
        XCTAssertEqual(lanePhrase([1, 2], of: 3), "two right lanes")
        XCTAssertEqual(lanePhrase([0, 1], of: 4), "two left lanes")
        XCTAssertEqual(lanePhrase([1], of: 4), "second lane from the left")
        XCTAssertEqual(lanePhrase([2], of: 4), "second lane from the right")
        XCTAssertEqual(distancePhrase(805), "0.5 mi"); XCTAssertEqual(distancePhrase(1609), "1.0 mi")
        XCTAssertEqual(distancePhrase(300), "1000 ft"); XCTAssertEqual(distancePhrase(150), "500 ft")
    }

    func testSkipsMomentWhenEveryLaneWorks() {
        let all = [lane(["through"], "through"), lane(["through"], "through")]
        let mans = [man("depart", nil, before: 0, dist: 500, lanes: nil), man("fork", "slight_right", before: 500, dist: 100, lanes: all),
                    man("arrive", nil, before: 100, dist: 0, lanes: nil)]
        XCTAssertTrue(laneMoments(mans).isEmpty)
    }

    func testDisplayRule() {
        let m = laneMoments(backToBack())[0]
        XCTAssertEqual(laneDisplay(m, confidence: 0.8), .lanes(m))
        XCTAssertEqual(laneDisplay(m, confidence: 0.79), .spokenOnly(m.phrase))
        XCTAssertEqual(laneDisplay(m, confidence: nil), .spokenOnly(m.phrase), "unknown estimate draws no lanes")
        XCTAssertTrue(m.phrase.contains("lane"), "the exit's lane is still said")
    }

    func testJoinShiftsMomentIndices() throws {
        let m = laneMoments(backToBack())[0]
        let a = Route(distance_m: 1, duration_s: 1, geometry: LineString(coordinates: [[0, 0], [1, 1]]), snapped_origin: Coordinate(lat: 0, lon: 0),
                      snapped_destination: Coordinate(lat: 0, lon: 0), maneuvers: backToBack(), warnings: [], lane_moments: [m])
        let joined = Engine.join([a, a], stops: [Coordinate(lat: 0, lon: 0), Coordinate(lat: 0, lon: 0)])
        XCTAssertEqual(joined.lane_moments?.map(\.maneuver_index), [1, 5])
    }

    /// Graph fixture: four-lane motorway, exit 4A to the right at the end of a 1.2 km edge; `starts_at_m` is limited by the route start.
    func testExitOnGraph() throws {
        var f = Fixture(); f.signs = true
        f.nodes = [(35.90, -78.90), (35.90, -78.88), (35.90, -78.87), (35.899, -78.875), (35.897, -78.872)]
        f.lanes = [1024, 1024, 1024, 33]  // none|none|none|through;slight_right (1 | 32)
        f.attrs.append(attrRecord(turnLanes: (0, 4)))
        var hw = FxEdge(u: 0, v: 1, w: 30_000, lenDm: 20_000, flags: 1 << 10, roadClass: 0, ref: "I 40"); hw.way = 10; hw.attr = 1
        var go = FxEdge(u: 1, v: 2, w: 30_000, lenDm: 9_000, flags: 1 << 10, roadClass: 0, ref: "I 40"); go.way = 11
        var ramp = FxEdge(u: 1, v: 3, w: 20_000, lenDm: 5_000, flags: EdgeFlag.link | 1 << 10, roadClass: 0, dest: "Cary", destRef: "US 1", exitRef: "4A"); ramp.way = 12
        var end = FxEdge(u: 3, v: 4, w: 20_000, lenDm: 3_000, flags: 1 << 10, roadClass: 3, name: "Main Street"); end.way = 13
        f.edges = [hw, go, ramp, end]
        let p = tmpPath(#function); try f.write(p)
        let r = try XCTUnwrap(try Engine(graphPath: p).route(RouteRequest(origin: Coordinate(lat: 35.90, lon: -78.8995),
                                                                       destination: Coordinate(lat: 35.8972, lon: -78.8722))).route)
        XCTAssertEqual(r.maneuvers[1].exit_ref, "4A")
        let m = try XCTUnwrap(r.lane_moments)
        XCTAssertEqual(m.count, 1, "\(r.maneuvers.map(\.instruction))")
        XCTAssertEqual(m[0].phrase, "right lane from 0.5 mi")
        XCTAssertEqual(m[0].target_lanes, [3]); XCTAssertEqual(m[0].exit_ref, "4A")
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String: Any])
        XCTAssertEqual((o["lane_moments"] as? [[String: Any]])?.first?["phrase"] as? String, "right lane from 0.5 mi")
    }

    /// LB-089: exit 4A where turn:lanes start 40 m before the junction; `upstream` is the `lanes` tag of the 1.5 km before it (nil: untagged).
    func shortTaggedExit(_ name: String, upstream: UInt8?) throws -> Route {
        var f = Fixture(); f.signs = true
        f.nodes = [(35.90, -78.90), (35.90, -78.8855), (35.90, -78.885), (35.90, -78.87), (35.899, -78.875), (35.897, -78.872)]
        f.lanes = [1024, 1024, 1024, 33]
        f.attrs.append(attrRecord(turnLanes: (0, 4)))
        f.attrs.append(attrRecord(lanes: upstream))
        var up = FxEdge(u: 0, v: 1, w: 30_000, lenDm: 15_000, flags: 1 << 10, roadClass: 0, ref: "I 40"); up.way = 9; up.attr = 2
        var hw = FxEdge(u: 1, v: 2, w: 30_000, lenDm: 400, flags: 1 << 10, roadClass: 0, ref: "I 40"); hw.way = 10; hw.attr = 1
        var go = FxEdge(u: 2, v: 3, w: 30_000, lenDm: 9_000, flags: 1 << 10, roadClass: 0, ref: "I 40"); go.way = 11
        var ramp = FxEdge(u: 2, v: 4, w: 20_000, lenDm: 5_000, flags: EdgeFlag.link | 1 << 10, roadClass: 0, dest: "Cary", destRef: "US 1", exitRef: "4A"); ramp.way = 12
        var end = FxEdge(u: 4, v: 5, w: 20_000, lenDm: 3_000, flags: 1 << 10, roadClass: 3, name: "Main Street"); end.way = 13
        f.edges = [up, hw, go, ramp, end]
        let p = tmpPath(name); try f.write(p)
        return try XCTUnwrap(try Engine(graphPath: p).route(RouteRequest(origin: Coordinate(lat: 35.90, lon: -78.8995),
                                                                       destination: Coordinate(lat: 35.8972, lon: -78.8722))).route)
    }

    func testTaggedLanesCarriedBackSameCount() throws {
        let r = try shortTaggedExit(#function, upstream: 4)
        XCTAssertEqual(r.maneuvers[1].lane_guidance?.starts_at_m, 40, "turn:lanes begin 40 m before")
        let m = try XCTUnwrap(r.lane_moments?.first)
        XCTAssertEqual(m.start_before_m, 810); XCTAssertEqual(m.lanes_from_m, 810); XCTAssertEqual(m.phrase, "right lane from 0.5 mi")
    }

    func testCountChangeMapsBySide() throws {
        let r = try shortTaggedExit(#function, upstream: 3)  // a lane is added near the exit: exit-side lane stays exit-side
        let m = try XCTUnwrap(r.lane_moments?.first)
        XCTAssertEqual(m.lanes_from_m, 810); XCTAssertEqual(m.side, "right"); XCTAssertEqual(m.target_lanes, [3])
    }

    func testSingleLaneUpstreamStopsTheCarry() throws {
        let r = try shortTaggedExit(#function, upstream: 1)
        let m = try XCTUnwrap(r.lane_moments?.first)
        XCTAssertEqual(m.start_before_m, 810, "the phrase is said from the usual distance"); XCTAssertEqual(m.lanes_from_m, 40)
    }

    func testNoLaneCountUpstreamGivesPhraseOnly() throws {
        let r = try shortTaggedExit(#function, upstream: nil)
        let m = try XCTUnwrap(r.lane_moments?.first)
        XCTAssertEqual(m.phrase, "right lane from 0.5 mi"); XCTAssertEqual(m.lanes_from_m, 40, "no lane count there: no lanes drawn")
    }

    func testReachAndLanesFromOnPlainMoments() {
        let mans = [man("depart", nil, before: 0, dist: 3000, lanes: nil),
                    man("off_ramp", "slight_right", before: 3000, dist: 900, exit: "4A", lanes: exit4A, start: 40),
                    man("arrive", nil, before: 900, dist: 0, lanes: nil)]
        XCTAssertEqual(laneMoments(mans)[0].lanes_from_m, 40)
        XCTAssertEqual(laneMoments(mans, reach: [1: 2000])[0].lanes_from_m, 810)
        XCTAssertEqual(laneMoments(mans, reach: [1: 300])[0].lanes_from_m, 300)
        XCTAssertEqual(laneMoments(mans)[0].start_before_m, 810)
    }
}
