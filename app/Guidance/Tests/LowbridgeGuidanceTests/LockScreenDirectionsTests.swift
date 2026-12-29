import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

/// What the Lock Screen and the Dynamic Island say during a drive, and how often they are told.
final class LockScreenDirectionsTests: XCTestCase {
    private func man(_ type: String, _ text: String, dist: Double, road: String = "", mod: String? = nil) -> Maneuver {
        var j: [String: Any] = ["type": type, "location": ["lat": 0, "lon": 0], "geometry_index": 0, "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": dist,
                                "duration_s": dist / 10, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "",
                                "instruction": text, "road": road, "distance_before_m": 0]
        j["modifier"] = mod
        return try! JSONDecoder().decode(Maneuver.self, from: JSONSerialization.data(withJSONObject: j))
    }

    private var trip: [Maneuver] {
        [man("depart", "Head north on State Street", dist: 300, road: "State Street"),
         man("turn", "Turn right onto Main Street", dist: 400, road: "Main Street", mod: "right"),
         man("turn", "Turn left onto Oak Street", dist: 2000, road: "Oak Street", mod: "left"),
         man("arrive", "Destination ahead", dist: 0)]
    }

    private func progress(step: Int, toStep: Double, remaining: Double, stop: Int? = nil) -> GuidanceProgress {
        GuidanceProgress(snappedPoint: GeoPoint(latitude: 0, longitude: 0), bearing: 0, offset_m: 0, step: step, toStep_m: toStep, toStep_s: toStep / 10,
                         remaining_m: remaining, remaining_s: remaining / 10, stopArrival: stop)
    }

    private func read(_ p: GuidanceProgress?, lost: Bool = false, rerouting: Bool = false, latched: Bool = false, side: StreetSide? = nil,
                      partial: Bool = false, arrival: Date? = nil, rest: Double = 0, beginner: Bool = false) -> LockScreenDirections {
        LockScreenDirections.of(trip, progress: p, lost: lost, rerouting: rerouting, latched: latched, side: side, partial: partial,
                                arrival: arrival, rest_m: rest, beginner: beginner)
    }

    func testTheNextTurnAndTheOneAfter() {
        let d = read(progress(step: 1, toStep: 120, remaining: 3000), arrival: Date(timeIntervalSinceReferenceDate: 1000))
        XCTAssertEqual(d.phase, .driving)
        XCTAssertEqual(d.step, 1)
        XCTAssertEqual(d.distance, "400 ft")
        XCTAssertEqual(d.words, "Right on Main Street")
        XCTAssertEqual(d.thenStep, 2)
        XCTAssertEqual(d.thenWords, "Left on Oak Street")
        XCTAssertEqual(d.arrival, Date(timeIntervalSinceReferenceDate: 1020))
        XCTAssertEqual(d.left, "1.9 mi")
    }

    func testNothingFromTheOldRouteOnceOffIt() {
        let p = progress(step: 1, toStep: 120, remaining: 3000)
        let d = read(p, lost: true, rerouting: true, arrival: Date())
        XCTAssertEqual(d, LockScreenDirections(phase: .offRoute, words: "Finding a new route"))
        XCTAssertEqual(read(p, lost: true).words, "Off the route")
        XCTAssertEqual(read(p, lost: true, rerouting: true, beginner: true).words, "Finding a new way")
    }

    func testStopsAndTheArrival() {
        let s = read(progress(step: 2, toStep: 5, remaining: 2000, stop: 1))
        XCTAssertEqual(s.phase, .stop)
        XCTAssertEqual(s.words, "Stop 1")
        XCTAssertEqual(s.distance, "")
        XCTAssertNil(s.step)
        let a = read(progress(step: 3, toStep: 2, remaining: 2), latched: true, side: .right)
        XCTAssertEqual(a, LockScreenDirections(phase: .arrived, words: "You have arrived", detail: "Your destination is on the right"))
        XCTAssertEqual(read(nil, latched: true).phase, .arrived)  // it stays once reached
        XCTAssertEqual(read(nil).phase, .waiting)
    }

    func testTheEndOfAFirstStretchIsNotTheArrival() {
        let d = read(progress(step: 3, toStep: 5, remaining: 5), partial: true, rest: 100_000)
        XCTAssertEqual(d.phase, .driving)
        XCTAssertEqual(d.words, "Planning the rest of the trip")
        XCTAssertEqual(d.left, "62 mi")
    }

    func testDistances() {
        XCTAssertEqual(LockScreenDirections.distanceWords(0), "50 ft")
        XCTAssertEqual(LockScreenDirections.distanceWords(100), "350 ft")
        XCTAssertEqual(LockScreenDirections.distanceWords(400), "0.2 mi")
        XCTAssertEqual(LockScreenDirections.distanceWords(32_000), "20 mi")
    }

    func testPacing() {
        var pacer = LockScreenPacer()
        let a = read(progress(step: 1, toStep: 120, remaining: 3000)), b = read(progress(step: 1, toStep: 90, remaining: 2970))
        let turned = read(progress(step: 2, toStep: 390, remaining: 2390))
        XCTAssertTrue(pacer.take(a, at: 0))
        XCTAssertFalse(pacer.take(a, at: 30))     // nothing new
        XCTAssertFalse(pacer.take(b, at: 0.5))    // too soon for a new distance
        XCTAssertTrue(pacer.take(b, at: 31))
        XCTAssertTrue(pacer.take(turned, at: 31.2))  // a new turn does not wait
        XCTAssertTrue(pacer.take(turned, at: 92))    // standing still: said again before it looks out of date
        XCTAssertLessThan(LockScreenPacer.refresh_s, LockScreenPacer.staleAfter_s)
    }
}
