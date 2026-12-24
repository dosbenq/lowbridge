import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class WatchFeedTests: XCTestCase {
    func turn(_ type: String = "turn", lat: Double = 35.0, road: String = "Main Street", exit: String = "") throws -> Maneuver {
        let json: [String: Any] = ["type": type, "location": ["lat": lat, "lon": -78.9], "geometry_index": 0, "bearing_before_deg": 0, "bearing_after_deg": 0,
                                   "distance_m": 0, "duration_s": 0, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": exit,
                                   "instruction": "Turn right", "road": road, "distance_before_m": 0]
        return try JSONDecoder().decode(Maneuver.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func card(_ distance: String, arrival: Double = 6000) -> WatchCard {
        WatchCard(phase: .driving, symbol: "arrow.turn.up.right", distance: distance, road: "Main Street", arrival: arrival)
    }

    func testTapsOnceWhenTheTurnIsNear() throws {
        var feed = WatchFeed()
        let m = try turn()
        XCTAssertNil(feed.next(card("0.5 mi"), turn: (m, 800), speed_mps: 15, now: 1000)?.tap)  // 150 m is the tap distance at 15 m/s
        XCTAssertNotNil(feed.next(card("500 ft"), turn: (m, 150), speed_mps: 15, now: 1001)?.tap)
        XCTAssertNil(feed.next(card("300 ft"), turn: (m, 90), speed_mps: 15, now: 1002)?.tap)
    }

    func testTapDistanceFollowsSpeedWithinLimits() {
        XCTAssertEqual(WatchFeed.tapDistance(speed_mps: 0), 80)
        XCTAssertEqual(WatchFeed.tapDistance(speed_mps: 20), 200)
        XCTAssertEqual(WatchFeed.tapDistance(speed_mps: 60), 400)
        XCTAssertEqual(WatchFeed.tapDistance(speed_mps: -1), 150)
    }

    func testNextTurnTapsAgainAndRerouteDoesNotRepeat() throws {
        var feed = WatchFeed()
        let first = try turn(lat: 35.0), second = try turn(lat: 35.01)
        XCTAssertNotNil(feed.next(card("200 ft"), turn: (first, 60), speed_mps: 10, now: 1000)?.tap)
        XCTAssertNotNil(feed.next(card("200 ft"), turn: (second, 60), speed_mps: 10, now: 1001)?.tap)
        XCTAssertNil(feed.next(card("150 ft"), turn: (first, 45), speed_mps: 10, now: 1020)?.tap)  // the same place after a reroute
    }

    func testNoTapForContinueDepartOrWhileRerouting() throws {
        var feed = WatchFeed()
        XCTAssertNil(feed.next(card("50 ft"), turn: (try turn("continue"), 10), speed_mps: 10, now: 1000)?.tap)
        XCTAssertNil(feed.next(card("40 ft"), turn: (try turn("depart"), 10), speed_mps: 10, now: 1001)?.tap)
        XCTAssertNil(feed.next(WatchCard(phase: .rerouting), turn: (try turn(), 10), speed_mps: 10, now: 1002)?.tap)
    }

    func testSendsOnChangeAndHeartbeatOnly() throws {
        var feed = WatchFeed()
        XCTAssertNotNil(feed.next(card("2.0 mi"), turn: nil, speed_mps: 20, now: 1000))
        XCTAssertNil(feed.next(card("2.0 mi", arrival: 6010), turn: nil, speed_mps: 20, now: 1001))  // same minute
        XCTAssertNotNil(feed.next(card("1.9 mi"), turn: nil, speed_mps: 20, now: 1002))
        XCTAssertNotNil(feed.next(card("1.9 mi", arrival: 6120), turn: nil, speed_mps: 20, now: 1003))
        XCTAssertNotNil(feed.next(card("1.9 mi", arrival: 6120), turn: nil, speed_mps: 0, now: 1013.5))  // stopped: still heard from
    }

    func testCardSurvivesTheMessage() {
        var c = card("0.3 mi"); c.tap = "t"; c.sentAt = 12
        XCTAssertEqual(WatchCard(message: c.message), c)
        XCTAssertNil(WatchCard(message: ["other": 1]))
    }

    func testRoadLine() throws {
        XCTAssertEqual(WatchCard.roadLine(try turn()), "Main Street")
        XCTAssertEqual(WatchCard.roadLine(try turn("off_ramp", road: "Duke Street", exit: "4A")), "Exit 4A · Duke Street")
        XCTAssertEqual(WatchCard.roadLine(try turn(road: "")), "Turn right")
        XCTAssertEqual(WatchCard.roadLine(try turn("arrive", road: "Elm")), "Destination")
    }
}
