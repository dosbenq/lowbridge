import XCTest
@testable import LowbridgeGuidance

final class StopActionsTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_000)
    private let a = UUID(), b = UUID(), c = UUID()

    func testASecondStopNeverTakesTheFirstOnesButton() {
        var s = StopActions()
        s.add(.remove, stop: a, name: "Shell", now: t)
        s.add(.retry, stop: b, name: "Cafe", now: t.addingTimeInterval(3))
        XCTAssertEqual(s.places.map { $0?.name }, ["Shell", "Cafe"])
        XCTAssertEqual(s.nextExpiry, t.addingTimeInterval(15))
    }

    func testTheOtherButtonStaysWhereItIsWhenOneRunsOut() {
        var s = StopActions()
        s.add(.remove, stop: a, name: "Shell", now: t)
        s.add(.retry, stop: b, name: "Cafe", now: t.addingTimeInterval(3))
        s.expire(now: t.addingTimeInterval(15))
        XCTAssertNil(s.places[0])
        XCTAssertEqual(s.places[1]?.stop, b)
        XCTAssertEqual(s.take(b)?.kind, .retry)
        XCTAssertTrue(s.isEmpty)
    }

    func testAThirdReplacesTheOldestAndARetryThatWorksKeepsItsPlace() {
        var s = StopActions()
        s.add(.remove, stop: a, name: "Shell", now: t)
        s.add(.retry, stop: b, name: "Cafe", now: t.addingTimeInterval(1))
        s.add(.remove, stop: c, name: "Bank", now: t.addingTimeInterval(2))
        XCTAssertEqual(s.places.map { $0?.name }, ["Bank", "Cafe"])
        s.add(.remove, stop: b, name: "Cafe", now: t.addingTimeInterval(4))
        XCTAssertEqual(s.places[1]?.kind, .remove)
    }

    func testAReachedStopLosesItsButton() {
        var s = StopActions()
        s.add(.remove, stop: a, name: "Shell", now: t)
        s.expire(now: t.addingTimeInterval(1)) { $0.stop == self.a }
        XCTAssertTrue(s.isEmpty)
        XCTAssertNil(s.take(a))
    }
}
