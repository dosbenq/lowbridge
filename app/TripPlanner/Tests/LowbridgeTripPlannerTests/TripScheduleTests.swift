import XCTest
@testable import LowbridgeTripPlanner

/// NAV-25 (US-33): the live trip's timetable and the arrive-by check.
final class TripScheduleTests: XCTestCase {
    let tz = TimeZone(identifier: "America/New_York")!
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c }
    func at(_ h: Int, _ m: Int, day: Int = 8) -> Date { cal.date(from: DateComponents(year: 2027, month: 1, day: day, hour: h, minute: m))! }
    var text: ScheduleText { ScheduleText(timeZone: tz, locale: Locale(identifier: "en_US")) }
    func leg(_ to: String, _ min: Double, _ mi: Double = 10) -> ScheduleLeg { ScheduleLeg(to: to, distanceM: mi * 1609.344, durationS: min * 60) }

    func testTimetableAddsFiveMinutesAtEachStop() {
        let s = TripSchedule(departure: at(17, 0), legs: [leg("Shell", 20), leg("Starbucks", 15), leg("Home", 30)])
        XCTAssertEqual(s.rows.map(\.name), ["Shell", "Starbucks", "Home"])
        XCTAssertEqual(s.rows[0].arrive, at(17, 20)); XCTAssertEqual(s.rows[0].leave, at(17, 25))
        XCTAssertEqual(s.rows[1].arrive, at(17, 40)); XCTAssertEqual(s.rows[1].leave, at(17, 45))
        XCTAssertEqual(s.rows[2].arrive, at(18, 15)); XCTAssertNil(s.rows[2].leave); XCTAssertTrue(s.rows[2].isDestination)
        XCTAssertEqual(s.arrival, at(18, 15))
        XCTAssertEqual(s.driveS, 65 * 60); XCTAssertEqual(s.stopS, 10 * 60)
        XCTAssertEqual(s.totalS, 75 * 60); XCTAssertEqual(s.distanceM, 30 * 1609.344, accuracy: 0.01)
        XCTAssertNil(s.deadline)
    }

    func testOnTimeWithSpareMinutes() {
        // 41 min of driving, 1 stop: arrive 17:46; deadline 18:00 -> 14 min spare, buffer = max(10% of 41 min = 4.1 -> 5, ...) = 5
        let s = TripSchedule(departure: at(17, 0), legs: [leg("Gas", 20), leg("Movie", 21)], deadline: at(18, 0))
        let d = try! XCTUnwrap(s.deadline)
        XCTAssertEqual(d.arrival, at(17, 46)); XCTAssertEqual(d.spareMin, 14); XCTAssertEqual(d.bufferMin, 5); XCTAssertEqual(d.status, .on_time)
        XCTAssertNil(d.achievableDeadline)
        XCTAssertEqual(text.deadlineLine(d, now: at(16, 55)), "Arrive 5:46 PM, 14 min before 6:00 PM")
        XCTAssertNil(text.advice(d, stops: 1, leavingNow: true, now: at(16, 55)))
        XCTAssertEqual(d.leaveBy, at(17, 0).addingTimeInterval(9 * 60))  // 18:00 - 41 min - 5 min stop - 5 min buffer = 17:09
    }

    func testTightIsInsideTheBuffer() {
        let s = TripSchedule(departure: at(17, 0), legs: [leg("A", 60)], deadline: at(18, 3))  // spare 3, buffer 6
        let d = try! XCTUnwrap(s.deadline)
        XCTAssertEqual(d.bufferMin, 6); XCTAssertEqual(d.spareMin, 3); XCTAssertEqual(d.status, .tight)
        XCTAssertEqual(text.deadlineLine(d, now: at(16, 0)), "Arrive 6:00 PM, only 3 min before 6:03 PM")
        XCTAssertEqual(d.achievableDeadline, at(18, 10))  // arrival 18:00 + 6 buffer = 18:06 -> up to 18:10
    }

    func testLateIsAConflictWithWaysOut() {
        let s = TripSchedule(departure: at(17, 0), legs: [leg("A", 30), leg("B", 40)], deadline: at(17, 50))  // arrival 17:75 = 18:15
        let d = try! XCTUnwrap(s.deadline)
        XCTAssertEqual(d.status, .late); XCTAssertEqual(d.spareMin, -25)
        XCTAssertEqual(text.deadlineLine(d, now: at(16, 0)), "Arrive 6:15 PM, 25 min after 5:50 PM")
        XCTAssertEqual(text.advice(d, stops: 1, leavingNow: true, now: at(16, 0)),
                       "You could skip a stop (each costs 5 min and its detour) or aim for 6:25 PM instead.")
        XCTAssertEqual(text.advice(d, stops: 1, leavingNow: false, now: at(16, 0)),
                       "You could skip a stop (each costs 5 min and its detour), leave earlier or aim for 6:25 PM instead.")
        XCTAssertEqual(text.advice(d, stops: 0, leavingNow: true, now: at(16, 0)), "You could aim for 6:25 PM instead.")
    }

    func testBufferIsTheSolversRule() {
        let c = SolverConfig()
        XCTAssertEqual(c.bufferS(driveS: 10 * 60), 5 * 60)       // short: at least 5 min
        XCTAssertEqual(c.bufferS(driveS: 100 * 60), 10 * 60)     // 10%
        XCTAssertEqual(c.bufferS(driveS: 600 * 60), 15 * 60)     // long: at most 15 min
    }

    func testPlannedDepartureLeavesTheBufferButNeverInThePast() {
        let dl = at(20, 0), now = at(15, 0)
        // 60 min drive + 1 stop (5) + buffer 6 = 71 min before 20:00
        XCTAssertEqual(TripSchedule.plannedDeparture(deadline: dl, driveS: 3600, stops: 1, now: now), at(18, 49))
        XCTAssertEqual(TripSchedule.plannedDeparture(deadline: dl, driveS: 3600, stops: 1, now: at(19, 30)), at(19, 30))  // already past it: leave now
        // and the check at that departure has exactly the buffer as spare
        let s = TripSchedule(departure: at(18, 49), legs: [leg("A", 30), leg("B", 30)], deadline: dl)
        XCTAssertEqual(s.deadline?.spareMin, 6); XCTAssertEqual(s.deadline?.status, .on_time)
    }

    func testClockWords() {
        let now = at(10, 0)
        XCTAssertEqual(text.clock(at(18, 5), now: now), "6:05 PM")
        XCTAssertEqual(text.clock(at(8, 0, day: 9), now: now), "tomorrow 8:00 AM")
        XCTAssertTrue(text.clock(at(8, 0, day: 12), now: now).hasSuffix("8:00 AM"))
        XCTAssertEqual(ScheduleText.minutes(75), "1 h 15 min"); XCTAssertEqual(ScheduleText.minutes(120), "2 h"); XCTAssertEqual(ScheduleText.minutes(9), "9 min")
    }
}
