import Foundation
@testable import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class HardLeftNoteTests: XCTestCase {
    func left(_ road: String, from: String = "Side Street", uTurn: Bool = false) -> UnlitLeft {
        UnlitLeft(geometry_index: 1, location: Coordinate(lat: 36, lon: -79), maneuver_index: nil, road: road, from_road: from, u_turn: uTurn)
    }
    func route(_ lefts: [UnlitLeft]?) -> Route {
        var r = Route(distance_m: 100, duration_s: 60, geometry: LineString(coordinates: []), snapped_origin: Coordinate(lat: 36, lon: -79),
                      snapped_destination: Coordinate(lat: 36, lon: -79), maneuvers: [], warnings: [])
        r.unlit_lefts = lefts
        return r
    }
    func tradeoff(_ chosen: String, before: Int, after: Int, reason: String? = nil, extra: Double = 130) -> LeftsTradeoff {
        LeftsTradeoff(chosen: chosen, reason: reason, extra_s: extra, added_s: extra, cap_s: 240, before: before, after: after)
    }

    func testNothingWhenTheOptionWasOff() {
        XCTAssertNil(HardLeftNote(route: route(nil), tradeoff: nil))
    }

    func testAvoidedWithItsCostAndTheMinutesOfTheCards() {
        let n = HardLeftNote(route: route([]), tradeoff: tradeoff("changed", before: 1, after: 0))
        XCTAssertEqual(n?.title, "Avoids 1 hard left · 2 min longer")
        XCTAssertEqual(n?.clear, true)
        XCTAssertEqual(HardLeftNote(route: route([]), tradeoff: tradeoff("changed", before: 2, after: 0), addedMinutes: 3)?.title, "Avoids 2 hard lefts · 3 min longer")
        XCTAssertEqual(HardLeftNote(route: route([]), tradeoff: tradeoff("changed", before: 1, after: 0, extra: 10))?.title, "Avoids 1 hard left · about the same time")
        XCTAssertEqual(HardLeftNote(route: route([left("Main St")]), tradeoff: tradeoff("changed", before: 3, after: 1))?.title, "Avoids 2 hard lefts, 1 left to make · 2 min longer")
    }

    func testOneThatStaysIsNamedWithWhatToLookFor() {
        let n = HardLeftNote(route: route([left("Ellis Road")]), tradeoff: tradeoff("unchanged", before: 1, after: 1, reason: "over_cap", extra: 0))
        XCTAssertEqual(n?.title, "1 hard left on this route")
        XCTAssertEqual(n?.turns, ["Left onto Ellis Road"])
        XCTAssertEqual(n?.text, "The map shows no light there. Look for one, and for traffic from both directions. Going round takes much longer.")
        XCTAssertEqual(n?.clear, false)
    }

    func testAClearRouteDoesNotPromiseIt() {
        let n = HardLeftNote(route: route([]), tradeoff: tradeoff("unchanged", before: 0, after: 0, reason: "none_on_route", extra: 0))
        XCTAssertEqual(n?.title, "No hard left found on the map")
        XCTAssertEqual(n?.text, "The map can miss a light or a turn, so look before every left.")
    }

    func testUnnamedRoadsUTurnsAndALongList() {
        let lefts = [left("", from: "Ellis Road"), left("Main St", uTurn: true), left("", from: ""), left("A"), left("B")]
        XCTAssertEqual(HardLeftNote(route: route(lefts), tradeoff: nil)?.turns, ["Left off Ellis Road", "U-turn on Main St", "A left turn", "and 2 more"])
    }
}
