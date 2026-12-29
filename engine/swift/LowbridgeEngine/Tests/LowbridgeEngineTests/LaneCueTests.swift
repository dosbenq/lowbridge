import Foundation
import XCTest
@testable import LowbridgeEngine

/// Lane cues (route.md 1.17). Fixture: a road north through nodes 0, 1, 2, 3 (about 220 m apart) with a cross road east and west
/// at node 2. Edge 0-1 is the road before, 1-2 the approach (tagged or not), 2-3 beyond the junction.
final class LaneCueTests: XCTestCase {
    let T: UInt16 = 1, L: UInt16 = 2, R: UInt16 = 16, SR: UInt16 = 32, MTL: UInt16 = 256, N: UInt16 = 1024

    func road(before: UInt8, approach: [UInt16] = [], approachLanes: UInt8 = 2, bothWays: UInt8 = 0, beyondLanes: UInt8 = 2) -> Fixture {
        var f = Fixture()
        f.nodes = [(35.900, -78.900), (35.902, -78.900), (35.904, -78.900), (35.906, -78.900), (35.904, -78.898), (35.904, -78.902)]
        f.lanes = approach
        f.attrs.append(attrRecord(lanes: before))                                                       // 1
        f.attrs.append(approach.isEmpty ? attrRecord(lanes: approachLanes, bothWays: bothWays)
                                        : attrRecord(lanes: approachLanes, turnLanes: (0, UInt8(approach.count))))  // 2
        f.attrs.append(attrRecord(lanes: beyondLanes))                                                  // 3
        for (u, v, name, way, attr) in [(0, 1, "Main St", UInt64(10), UInt32(1)), (1, 2, "Main St", 20, 2), (2, 3, "Main St", 30, 3),
                                        (2, 4, "East St", 40, 3), (2, 5, "West St", 50, 3)] {
            var e = FxEdge(u: u, v: v, w: 2_220, flags: 1 << 10, roadClass: 4, name: name)
            e.lenDm = 2_220; e.way = way; e.attr = attr
            f.edges.append(e)
        }
        return f
    }

    func route(_ f: Fixture, to d: (Double, Double), _ name: String = #function) throws -> Route {
        let p = tmpPath(name); try f.write(p)
        return try XCTUnwrap(try Engine(graphPath: p).route(RouteRequest(origin: Coordinate(lat: 35.9001, lon: -78.900),
                                                                       destination: Coordinate(lat: d.0, lon: d.1))).route)
    }
    let north = (35.9055, -78.900), east = (35.904, -78.8985), west = (35.904, -78.9015)

    func testARightLaneThatBecomesTurnOnlyTrapsTheDriverGoingStraight() throws {
        let t = try XCTUnwrap(try route(road(before: 2, approach: [T, R]), to: north).lane_traps)
        XCTAssertEqual(t.map(\.kind), ["turns_off"]); XCTAssertEqual(t.map(\.side), ["right"]); XCTAssertEqual(t.map(\.count), [1])
        XCTAssertEqual(t.first?.lanes, [["through"], ["right"]])
        XCTAssertEqual(t.first?.distance_m ?? 0, 433, accuracy: 3)  // what is left of the first edge, and the approach
    }

    func testATurnPocketBesideTheThroughLanesTrapsNobody() throws {
        XCTAssertEqual(try route(road(before: 2, approach: [L, T, T], approachLanes: 3), to: north).lane_traps, [])
        XCTAssertEqual(try route(road(before: 0, approach: [T, R]), to: north).lane_traps, [], "no count before: no claim")
        XCTAssertEqual(try route(road(before: 2, approach: [T, R]), to: east, "turning").lane_traps, [], "the route turns there")
    }

    func testALaneThatEnds() throws {
        let t = try XCTUnwrap(try route(road(before: 3, approach: [T, T, 512], approachLanes: 3), to: north).lane_traps)  // 512: merge_to_right
        XCTAssertEqual(t.map(\.kind), ["ends"]); XCTAssertEqual(t.map(\.side), ["right"])
    }

    func testAdviceForAnExitStartsPastALaneThatEndsOnItsSide() {
        func man(_ type: String, _ dist: Double) -> Maneuver {
            Maneuver(type: type, modifier: nil, location: Coordinate(lat: 35.9, lon: -78.9), geometry_index: 0, bearing_before_deg: 0,
                     bearing_after_deg: 0, distance_m: dist, duration_s: 0, street_name: "", ref: "", destination: "",
                     destination_ref: "", exit_ref: "", instruction: "", road: "", distance_before_m: 0, lane_guidance: nil)
        }
        let mans = [man("depart", 1_334), man("off_ramp", 300)]
        let exit = LaneMoment(maneuver_index: 1, kind: "exit", location: Coordinate(lat: 35.9, lon: -78.9), road: "", exit_ref: "4A",
                              lane_count: 3, target_lanes: [2], side: "right", start_before_m: 800, lanes_from_m: 800,
                              chained_to_previous: false, phrase: "right lane from 0.5 mi")
        func trap(_ side: String, at: Double) -> LaneTrap {
            LaneTrap(distance_m: at, geometry_index: 0, location: exit.location, kind: "ends", side: side, count: 1, lanes: [])
        }
        let cut = startAfterTraps([exit], mans, [trap("right", at: 820)])[0]
        XCTAssertEqual([cut.start_before_m, cut.lanes_from_m], [510, 510])
        XCTAssertEqual(cut.phrase, "right lane from 0.3 mi")
        XCTAssertEqual(startAfterTraps([exit], mans, [trap("left", at: 820)]), [exit], "the other side")
        XCTAssertEqual(startAfterTraps([exit], mans, [trap("right", at: 400)]), [exit], "gone before the advice starts")
        XCTAssertEqual(startAfterTraps([exit], mans, [trap("right", at: 1_400)]), [exit], "past the exit")
    }

    func testNoPaintedLanesGivesTheSideToTurnFrom() throws {
        let r = try route(road(before: 2), to: east)
        XCTAssertEqual(r.maneuvers[1].lane_advice, LaneAdvice(side: "right", lanes: 2, center_turn_lane: false))
        XCTAssertNil(r.maneuvers[1].lane_guidance)
        XCTAssertNil(try route(road(before: 1, approachLanes: 1), to: east, "one lane").maneuvers[1].lane_advice, "no choice to make")
        XCTAssertNil(try route(road(before: 2, approach: [T, T]), to: east, "tags").maneuvers[1].lane_advice, "the painted lanes say otherwise")
        XCTAssertEqual(try route(road(before: 1, approachLanes: 1, bothWays: 1), to: west, "centre").maneuvers[1].lane_advice,
                       LaneAdvice(side: "left", lanes: 1, center_turn_lane: true))
        XCTAssertNil(try route(road(before: 1, approachLanes: 1, bothWays: 1), to: east, "centre right").maneuvers[1].lane_advice)
    }

    func man(_ type: String, _ mod: String?, dist: Double, lanes: [LaneGuidance.Lane]? = nil) -> Maneuver {
        Maneuver(type: type, modifier: mod, location: Coordinate(lat: 35.9, lon: -78.9), geometry_index: 0, bearing_before_deg: 0, bearing_after_deg: 0,
                 distance_m: dist, duration_s: 0, street_name: "", ref: "", destination: "", destination_ref: "", exit_ref: "", instruction: "",
                 road: "", distance_before_m: 0, lane_guidance: lanes.map { LaneGuidance(lanes: $0, starts_at_m: 0) })
    }
    var twoRight: [LaneGuidance.Lane] {
        [.init(indications: ["through"], valid: false, preferred: false, active_indication: nil),
         .init(indications: ["right"], valid: true, preferred: true, active_indication: "right"),
         .init(indications: ["right"], valid: true, preferred: true, active_indication: "right")]
    }

    func testTheNextTurnPicksTheLaneWithoutLaneDataOnIt() {
        var mans = [man("depart", nil, dist: 1000), man("turn", "right", dist: 100, lanes: twoRight), man("continue", "straight", dist: 100),
                    man("turn", "left", dist: 500), man("arrive", nil, dist: 0)]
        applyLaneLookahead(&mans)
        XCTAssertEqual(mans[1].lane_guidance?.lanes.map(\.preferred), [false, true, false], "a change of road name is looked past")
        var far = [man("depart", nil, dist: 1000), man("turn", "right", dist: 600, lanes: twoRight), man("turn", "left", dist: 500), man("arrive", nil, dist: 0)]
        applyLaneLookahead(&far)
        XCTAssertEqual(far[1].lane_guidance?.lanes.map(\.preferred), [false, true, true], "600 m is time enough to move later")
    }

    func testMoveOverAfterATurnWhenTheNextComesAtOnce() throws {
        let p = tmpPath(#function); try road(before: 2).write(p)
        let g = try Engine(graphPath: p).graph
        let pieces = [(e: 0, pts: [LL](), part: 1.0), (e: 1, pts: [LL](), part: 1.0)]
        func after(_ second: String, gap: Double) -> String? {
            var mans = [man("depart", nil, dist: 200), man("turn", "right", dist: gap), man("turn", second, dist: 300), man("arrive", nil, dist: 0)]
            mans[1].geometry_index = 1
            applyLaneCues(g, &mans, pieces, [0, 1])
            return mans[1].lane_after
        }
        XCTAssertEqual(after("left", gap: 100), "left")
        XCTAssertNil(after("right", gap: 100), "the lane turned into is already on that side")
        XCTAssertNil(after("left", gap: 400), "the turn prompt has time")
    }
}
