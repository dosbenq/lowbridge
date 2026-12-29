import XCTest
@testable import LowbridgeGuidance

final class ArrivalShareTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func message(_ to: ArrivalShare.Destination, arrival: Date, departure: Date? = nil, now: Date) -> String {
        // the system puts a narrow no-break space before AM and PM; compare with a plain one
        ArrivalShare.message(to: to, arrival: arrival, departure: departure, now: now, calendar: calendar, locale: locale)
            .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testDriving() {
        XCTAssertEqual(message(.place("Durham Bulls Athletic Park"), arrival: date(29, 16, 5), now: date(29, 15, 30)),
                       "I'm driving to Durham Bulls Athletic Park. I expect to arrive around 4:05 PM.")
        XCTAssertEqual(message(.home, arrival: date(29, 16, 5), now: date(29, 15, 30)), "I'm driving home. I expect to arrive around 4:05 PM.")
        XCTAssertEqual(message(.work, arrival: date(29, 9, 0), now: date(29, 8, 30)), "I'm driving to work. I expect to arrive around 9:00 AM.")
        XCTAssertEqual(message(.unnamed, arrival: date(29, 16, 5), now: date(29, 15, 30)), "I'm on my way. I expect to arrive around 4:05 PM.")
    }

    func testBeforeTheDriveItSaysWhenTheDriverWouldLeave() {
        XCTAssertEqual(message(.place("RDU Airport"), arrival: date(29, 16, 5), departure: date(29, 15, 30), now: date(29, 15, 0)),
                       "I plan to leave at 3:30 PM and get to RDU Airport around 4:05 PM.")
        XCTAssertEqual(message(.home, arrival: date(29, 16, 5), departure: date(29, 15, 30), now: date(29, 15, 30)),
                       "I plan to leave at 3:30 PM and get home around 4:05 PM.")
        XCTAssertEqual(message(.unnamed, arrival: date(29, 16, 5), departure: date(29, 15, 30), now: date(29, 15, 30)),
                       "I plan to leave at 3:30 PM and arrive around 4:05 PM.")
    }

    func testAnotherDayIsNamed() {
        let late = message(.home, arrival: date(30, 0, 40), now: date(29, 23, 50))
        XCTAssertTrue(late.contains("Wed") && late.contains("12:40 AM"), late)
        let tomorrow = message(.unnamed, arrival: date(30, 9, 45), departure: date(30, 9, 0), now: date(29, 20, 0))
        XCTAssertEqual(tomorrow.components(separatedBy: "Wed").count, 3, "both the departure and the arrival say the day: \(tomorrow)")
        let farAhead = message(.unnamed, arrival: date(29, 9, 45), departure: date(29, 9, 0), now: date(20, 9, 0))
        XCTAssertTrue(farAhead.contains("Dec 29") && !farAhead.contains("Tue"), farAhead)
    }

    func testALongDriveSaysTheTimeZone() {
        let long = message(.place("Atlanta"), arrival: date(29, 21, 0), now: date(29, 15, 0))
        XCTAssertTrue(long.hasSuffix("9:00 PM EST."), long)
        let short = message(.place("Atlanta"), arrival: date(29, 16, 0), now: date(29, 15, 0))
        XCTAssertFalse(short.contains("EST"), short)
    }

    func testDestinationFromTheNameTheAppShows() {
        XCTAssertEqual(ArrivalShare.Destination(name: " Isaac's Bagels "), .place("Isaac's Bagels"))
        for n in [nil, "", "  ", "Dropped pin", "Road", "Building", "Destination", "Your car"] {
            XCTAssertEqual(ArrivalShare.Destination(name: n), .unnamed, n ?? "nil")
        }
        // Home and Work win over the saved place's own name, which is usually its address
        XCTAssertEqual(ArrivalShare.Destination(name: "12 Example Street", isHome: true), .home)
        XCTAssertEqual(ArrivalShare.Destination(name: "34 Example Street", isWork: true), .work)
    }

    func testTheWordsPromiseNoUpdates() {
        let m = message(.home, arrival: date(29, 16, 5), now: date(29, 15, 30)).lowercased()
        for word in ["live", "update", "track", "follow", "will let"] { XCTAssertFalse(m.contains(word), "\(word): \(m)") }
    }
}
