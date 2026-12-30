import Foundation
import XCTest
@testable import LowbridgeGuidance

final class UsualDestinationTests: XCTestCase {
    var calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/New_York")!; return c }()
    let here = (lat: 36.0105, lon: -78.9210)
    let cafe = DriveEnd(lat: 35.9960, lon: -78.9030, name: "Cafe")

    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Double {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!.timeIntervalSince1970
    }
    func drive(_ day: Int, _ hour: Int, minutes: Double = 10, to end: DriveEnd? = nil) -> DriveRecord {
        let start = at(day, hour)
        return DriveRecord(id: "\(Int(start))", start: start, end: start + minutes * 60, from: DriveEnd(lat: here.lat, lon: here.lon), to: end ?? cafe)
    }
    func suggest(_ drives: [DriveRecord], now: Double? = nil, skip: [(lat: Double, lon: Double)] = []) -> UsualDestination? {
        UsualDestinations.suggest(drives, now: now ?? at(30, 8, 20), here: here, skip: skip, calendar: calendar)  // a Wednesday
    }

    func testThreeWeekdayMorningsMakeASuggestionWithTheTimesTaken() {
        let u = suggest([drive(21, 8, minutes: 9), drive(22, 8, minutes: 12), drive(23, 9, minutes: 10)])
        XCTAssertEqual(u?.end.name, "Cafe")
        XCTAssertEqual(u?.minutes, 9...12)
        XCTAssertEqual(u?.times, 3)
    }

    func testTwoDrivesAreNotAHabit() {
        XCTAssertNil(suggest([drive(21, 8), drive(22, 8)]))
    }

    func testAnotherTimeOfDayOrAWeekendDoesNotCount() {
        XCTAssertNil(suggest([drive(21, 17), drive(22, 17), drive(23, 17)]))
        XCTAssertNil(suggest([drive(19, 8), drive(20, 8), drive(26, 8)]))  // Saturdays and a Sunday
        XCTAssertNil(suggest([drive(21, 8), drive(22, 8), drive(23, 8)], now: at(27, 8, 20)))  // asked on a Sunday
    }

    func testHomeAndWorkAlreadyHaveTheirCards() {
        XCTAssertNil(suggest([drive(21, 8), drive(22, 8), drive(23, 8)], skip: [(lat: cafe.lat, lon: cafe.lon)]))
    }

    func testAPlaceWithNoNameIsNotSuggested() {
        let nameless = DriveEnd(lat: cafe.lat, lon: cafe.lon)
        XCTAssertNil(suggest([drive(21, 8, to: nameless), drive(22, 8, to: nameless), drive(23, 8, to: nameless)]))
    }
}
