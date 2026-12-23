import XCTest
@testable import LowbridgeTripPlanner

/// NAV-25c: the placeholders on the trip sheet end when no schedule is coming.
final class TripTimesStateTests: XCTestCase {
    func state(schedule: Bool = false, busy: Bool = false, route: Bool = true, error: Bool = false) -> TripTimesState {
        .of(hasSchedule: schedule, busy: busy, hasRoute: route, hasError: error)
    }

    func testScheduleOnScreenIsReadyWhateverElseIsTrue() {
        XCTAssertEqual(state(schedule: true), .ready)
        XCTAssertEqual(state(schedule: true, busy: true, error: true), .ready)
    }

    func testWhileARequestRunsItIsUpdating() {
        XCTAssertEqual(state(busy: true), .updating)
        XCTAssertEqual(state(busy: true, route: false), .updating)  // the first route of a new trip
    }

    func testAFailedRequestIsUnavailableNotUpdatingForever() {
        XCTAssertEqual(state(route: false, error: true), .unavailable)  // no route, an error: the usual failure
        XCTAssertEqual(state(route: false), .unavailable)               // no route and nothing running
        XCTAssertEqual(state(route: true, error: true), .unavailable)   // an error with an old route still around
    }

    func testBetweenAnEditAndItsRequestStartingItStaysUpdating() {
        XCTAssertEqual(state(busy: false, route: true, error: false), .updating)  // stops edited, the new request not started yet
    }

    /// The sequence of one failure: running, then failed.
    func testRunningThenFailing() {
        XCTAssertEqual(state(busy: true, route: true), .updating)
        XCTAssertEqual(state(busy: false, route: false, error: true), .unavailable)
    }
}
