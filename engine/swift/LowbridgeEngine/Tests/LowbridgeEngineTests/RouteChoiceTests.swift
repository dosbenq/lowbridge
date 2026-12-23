import XCTest
@testable import LowbridgeEngine

final class RouteChoiceTests: XCTestCase {
    private func f(_ min: Double, _ mi: Double, hw: Double? = nil, turns: Int = 5, toll: Bool? = nil, fit: VehicleFit? = nil, delay: Double? = nil) -> RouteFacts {
        RouteFacts(duration_s: min * 60, distance_m: mi * 1609.344, highwayShare: hw, turns: turns, hasToll: toll, trafficDelay_s: delay, vehicleFit: fit)
    }

    func testFastestIsTheSmallestDurationNotTheFirst() {
        let r = [f(40, 30), f(35, 33), f(50, 28)]
        XCTAssertEqual(RouteChoice.fastestIndex(r), 1)
        XCTAssertTrue(RouteChoice.tags(r, isTruck: false)[1].contains("Fastest"))
        XCTAssertFalse(RouteChoice.tags(r, isTruck: false)[0].contains("Fastest"))
    }

    func testUnknownTollsGiveNoTollTag() {
        let t = RouteChoice.tags([f(10, 5, toll: nil), f(12, 6, toll: false)], isTruck: false)
        XCTAssertFalse(t[0].contains("No tolls") || t[0].contains("Tolls"))
        XCTAssertTrue(t[1].contains("No tolls"))
    }

    func testFewerTurnsOnlyWhenStrictlyFewer() {
        let same = RouteChoice.tags([f(10, 5, turns: 6), f(11, 5, turns: 6)], isTruck: false)
        XCTAssertFalse(same.joined().contains("Fewer turns"))
        let diff = RouteChoice.tags([f(10, 5, turns: 9), f(11, 5, turns: 4)], isTruck: false)
        XCTAssertTrue(diff[1].contains("Fewer turns")); XCTAssertFalse(diff[0].contains("Fewer turns"))
        XCTAssertFalse(RouteChoice.tags([f(10, 5, turns: 3)], isTruck: false)[0].contains("Fewer turns"))  // a single route has nothing to be fewer than
    }

    func testVehicleFitOnlyForDimensionedProfiles() {
        XCTAssertFalse(RouteChoice.tags([f(10, 5, fit: .fits)], isTruck: false)[0].contains("Fits your vehicle"))
        XCTAssertTrue(RouteChoice.tags([f(10, 5, fit: .fits)], isTruck: true)[0].contains("Fits your vehicle"))
        XCTAssertTrue(RouteChoice.tags([f(10, 5, fit: .tight)], isTruck: true)[0].contains("Tight for your vehicle"))
    }

    func testWhySentenceUsesMeasuredDifferencesOnly() {
        let r = [f(30, 28, hw: 0.8, turns: 5, toll: true), f(38, 25, hw: 0.2, turns: 14, toll: false)]
        let s = RouteChoice.why(r, 1)
        XCTAssertTrue(s.hasPrefix("8 min slower"), s)
        XCTAssertTrue(s.contains("avoids the tolls") && s.contains("off the highway") && s.contains("9 more turns") && !s.contains("shorter"), s)  // three reasons at most, in the order that matters
        XCTAssertFalse(s.lowercased().contains("traffic"))  // no live traffic on these routes: no traffic claim
        XCTAssertEqual(RouteChoice.why(r, 0), "The fastest route right now.")
        let t = [f(30, 28, delay: 600), f(33, 28)]
        XCTAssertEqual(RouteChoice.why(t, 0), "The fastest route right now, including 10 min of traffic.")
        XCTAssertEqual(RouteChoice.why([f(30, 28), f(30.2, 28)], 1), "About the same time on a different road.")
    }

    /// The trip takes longer when it starts in the rush hour: arrive-by must leave earlier than the first guess says, then agree.
    func testArriveByConvergesWhenTheDurationDependsOnTheHour() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let arrival = now.addingTimeInterval(6 * 3600)
        // 40 min normally, 70 min when leaving in the window 3h..5h after now
        let dur: (Date) async -> Double? = { d in
            let h = d.timeIntervalSince(now) / 3600
            return h >= 3 && h < 5 ? 70 * 60 : 40 * 60
        }
        let r = await RouteChoice.solveArriveBy(arrival: arrival, now: now, firstGuess_s: 40 * 60, duration: dur)
        XCTAssertNotNil(r)
        XCTAssertTrue(r!.converged)
        XCTAssertEqual(r!.departure.addingTimeInterval(r!.duration_s).timeIntervalSince(arrival), 0, accuracy: 120)
        XCTAssertLessThanOrEqual(r!.passes, 3)
        XCTAssertEqual(r!.late_s, 0)
    }

    func testArriveByInThePastLeavesNowAndSaysHowLate() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let r = await RouteChoice.solveArriveBy(arrival: now.addingTimeInterval(20 * 60), now: now, firstGuess_s: 3000) { _ in 3000 }
        XCTAssertEqual(r?.departure, now)
        XCTAssertEqual(r?.late_s ?? 0, 1800, accuracy: 1)
    }

    func testArriveByStopsWhenThereIsNoAnswer() async {
        let r = await RouteChoice.solveArriveBy(arrival: Date().addingTimeInterval(7200), now: Date(), firstGuess_s: 600) { _ in nil }
        XCTAssertNil(r)
    }
}
