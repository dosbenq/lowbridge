import XCTest
@testable import LowbridgeGuidance

final class BreakReminderTests: XCTestCase {
    /// Drives from `from` to `to` (seconds), a fix every 5 s.
    private func drive(_ c: inout BreakClock, _ from: Double, _ to: Double, speed: Double = 29) {
        for t in stride(from: from, through: to, by: 5) { c.note(at: t, speed_mps: speed, accuracy_m: 8) }
    }

    func testDueAfterTwoHoursAndAgainOnlyTwoHoursAfterItWasSaid() {
        var c = BreakClock()
        drive(&c, 0, 7000)
        XCTAssertFalse(c.due(at: 7000))
        drive(&c, 7005, 7300)
        XCTAssertTrue(c.due(at: 7300))
        c.reminded(at: 7300)
        XCTAssertFalse(c.due(at: 7300))
        drive(&c, 7305, 14_000)
        XCTAssertFalse(c.due(at: 14_000))  // four hours of driving, but under two since the reminder
        drive(&c, 14_005, 14_600)
        XCTAssertTrue(c.due(at: 14_600))
    }

    func testARealStopStartsOverAndAShortOneDoesNot() {
        var c = BreakClock()
        drive(&c, 0, 3600)
        drive(&c, 3605, 3900, speed: 0)  // five minutes for gas
        drive(&c, 3905, 7300)
        XCTAssertTrue(c.due(at: 7300))
        drive(&c, 7305, 8100, speed: 0)  // thirteen minutes parked
        XCTAssertEqual(c.driving_s(at: 8100), 0)
        drive(&c, 8105, 9000)
        XCTAssertFalse(c.due(at: 9000))
        XCTAssertLessThan(c.driving_s(at: 9000), 900)
    }

    func testNoFixesForTenMinutesIsAStop() {
        var c = BreakClock()
        drive(&c, 0, 7000)
        drive(&c, 7700, 7800)  // the route was ended, the phone left in the car over a meal
        XCTAssertLessThan(c.driving_s(at: 7800), 200)
    }

    func testAParkedPhonesJumpDoesNotCutTheRest() {
        var c = BreakClock()
        drive(&c, 0, 3600)
        c.note(at: 4000, speed_mps: 6, accuracy_m: 30)    // one jump
        c.note(at: 4005, speed_mps: 0, accuracy_m: 30)
        c.note(at: 4010, speed_mps: 8, accuracy_m: 400)   // a poor fix
        drive(&c, 4300, 4400)                             // off again after nearly 12 minutes
        XCTAssertLessThan(c.driving_s(at: 4400), 200)
    }

    func testWalkingIsNotDrivingAndAStandingCarIsNotDue() {
        var c = BreakClock()
        drive(&c, 0, 9000, speed: 1.4)
        XCTAssertEqual(c.driving_s(at: 9000), 0)
        drive(&c, 10_000, 18_000)
        XCTAssertTrue(c.due(at: 18_000))
        XCTAssertFalse(c.due(at: 18_120))  // standing two minutes: not the moment
    }

    func testSurvivesSaving() throws {
        var c = BreakClock()
        drive(&c, 0, 7300)
        c.reminded(at: 7300)
        let back = try JSONDecoder().decode(BreakClock.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
        XCTAssertFalse(back.due(at: 7301))
    }

    func testNamesTheRestAreaBeforeANearerGasStation() {
        let exits = [BreakExit(along_m: 1000, number: "1", rest: true),            // too close to take
                     BreakExit(along_m: 5000, number: "12", gas: true, food: true),
                     BreakExit(along_m: 20_000, number: "", rest: true)]
        XCTAssertEqual(BreakStop.pick(exits, doneM: 0, speed_mps: 30)?.along_m, 20_000)
        XCTAssertEqual(BreakStop.pick(Array(exits.prefix(2)), doneM: 0, speed_mps: 30)?.number, "12")
        XCTAssertNil(BreakStop.pick([], doneM: 0, speed_mps: 30))
        XCTAssertNil(BreakStop.pick([BreakExit(along_m: 9000, number: "3")], doneM: 0, speed_mps: 30))
    }

    func testWords() {
        let lead = "You've been driving for 2 hours, so a break is a good idea."
        XCTAssertEqual(BreakText.line(driving_s: 7300, stop: nil), lead)
        XCTAssertEqual(BreakText.line(driving_s: 7300, stop: BreakExit(along_m: 0, number: "", rest: true), stop_s: 700),
                       lead + " The next rest area is about 12 minutes ahead.")
        XCTAssertEqual(BreakText.line(driving_s: 7300, stop: BreakExit(along_m: 0, number: "42", rest: true), stop_s: 700),
                       lead + " The next rest area is at exit 42, about 12 minutes ahead.")
        XCTAssertEqual(BreakText.line(driving_s: 7300, stop: BreakExit(along_m: 0, number: "7", serviceArea: true, rest: true), stop_s: 20),
                       lead + " The next service area is about 2 minutes ahead.")
        XCTAssertEqual(BreakText.line(driving_s: 7300, stop: BreakExit(along_m: 0, number: "12", gas: true, food: true), stop_s: 300),
                       lead + " Exit 12, about 5 minutes ahead, has gas and food.")
        XCTAssertEqual(BreakText.line(driving_s: 7300, stop: BreakExit(along_m: 0, number: "", food: true), stop_s: 300),
                       lead + " The next exit with food is about 5 minutes ahead.")
        XCTAssertEqual(BreakText.howLong(9000), "2 and a half hours")
        XCTAssertEqual(BreakText.howLong(60), "a while")
    }

    func testOnlyInAQuietStretch() {
        let v = 30.0
        XCTAssertTrue(BreakMoment.quiet(toStep_m: 20_000, driven_m: 5000, legSpeed: v, speed_mps: v, warning_m: nil))
        XCTAssertFalse(BreakMoment.quiet(toStep_m: 3300, driven_m: 5000, legSpeed: v, speed_mps: v, warning_m: nil))   // "In 2 miles" is coming
        XCTAssertFalse(BreakMoment.quiet(toStep_m: 100, driven_m: 5000, legSpeed: v, speed_mps: v, warning_m: nil))    // in the turn
        XCTAssertFalse(BreakMoment.quiet(toStep_m: 20_000, driven_m: 100, legSpeed: v, speed_mps: v, warning_m: nil))  // just turned
        XCTAssertFalse(BreakMoment.quiet(toStep_m: 20_000, driven_m: 5000, legSpeed: v, speed_mps: v, warning_m: 400)) // a warning first
        XCTAssertFalse(BreakMoment.quiet(toStep_m: 20_000, driven_m: 5000, legSpeed: v, speed_mps: 0, warning_m: nil)) // standing
        XCTAssertTrue(BreakMoment.clear(2000, speed_mps: v))
        XCTAssertFalse(BreakMoment.clear(300, speed_mps: v))
    }
}
