import Foundation
import XCTest
@testable import LowbridgeGuidance

/// NAV-25: after a reroute, a stop the driver has already reached never comes back, and the stops that are left keep their order,
/// whatever is added, moved or removed before the reroute is accepted.
final class StopEditsWhileDrivingTests: XCTestCase {
    func testInsertionNeverGoesBeforeReachedStops() {
        XCTAssertEqual(StopNumbering.insertionIndex(natural: 0, passed: 1, count: 3), 1)  // projected before the reached stop: still after it
        XCTAssertEqual(StopNumbering.insertionIndex(natural: 2, passed: 1, count: 3), 2)
        XCTAssertEqual(StopNumbering.insertionIndex(natural: 9, passed: 1, count: 3), 3)
        XCTAssertEqual(StopNumbering.insertionIndex(natural: 0, passed: 0, count: 0), 0)
    }

    func testReachedStopsCannotBeMovedOrRemoved() {
        var s = ["A", "B", "C"]  // A reached, the route not yet accepted
        XCTAssertFalse(StopNumbering.move(&s, from: IndexSet(integer: 0), to: 3, passed: 1)); XCTAssertEqual(s, ["A", "B", "C"])
        XCTAssertFalse(StopNumbering.move(&s, from: IndexSet(integer: 2), to: 0, passed: 1)); XCTAssertEqual(s, ["A", "B", "C"])  // not above A
        XCTAssertFalse(StopNumbering.remove(&s, at: IndexSet(integer: 0), passed: 1)); XCTAssertEqual(s, ["A", "B", "C"])
        XCTAssertTrue(StopNumbering.move(&s, from: IndexSet(integer: 2), to: 1, passed: 1)); XCTAssertEqual(s, ["A", "C", "B"])
        XCTAssertTrue(StopNumbering.remove(&s, at: IndexSet(integer: 2), passed: 1)); XCTAssertEqual(s, ["A", "C"])
    }

    func testMoveFollowsTheOnMoveConvention() {
        var s = ["A", "B", "C", "D"]
        XCTAssertTrue(StopNumbering.move(&s, from: IndexSet(integer: 0), to: 3, passed: 0)); XCTAssertEqual(s, ["B", "C", "A", "D"])
        XCTAssertTrue(StopNumbering.move(&s, from: IndexSet(integer: 3), to: 0, passed: 0)); XCTAssertEqual(s, ["D", "B", "C", "A"])
        XCTAssertTrue(StopNumbering.move(&s, from: IndexSet([0, 1]), to: 4, passed: 0)); XCTAssertEqual(s, ["C", "A", "D", "B"])
    }

    /// The whole story: A is reached, the driver adds N (which projects before A) and moves things, then the reroute is accepted.
    func testReachedStopDoesNotComeBackAndTheRestKeepTheirOrder() {
        var stops = ["A", "B", "C"], reached = 0
        let passed = 1  // A reached
        // a stop added from the sheet whose projection is "before A"
        stops.insert("N", at: StopNumbering.insertionIndex(natural: 0, passed: passed, count: stops.count))
        XCTAssertEqual(stops, ["A", "N", "B", "C"])
        // the driver tries to drag C above A, and to delete A: both refused
        XCTAssertFalse(StopNumbering.move(&stops, from: IndexSet(integer: 3), to: 0, passed: passed))
        XCTAssertFalse(StopNumbering.remove(&stops, at: IndexSet(integer: 0), passed: passed))
        // a legal reorder of what is left
        XCTAssertTrue(StopNumbering.move(&stops, from: IndexSet(integer: 3), to: 1, passed: passed))  // C before N
        XCTAssertEqual(stops, ["A", "C", "N", "B"])
        StopNumbering.commit(passed: passed, stops: &stops, reached: &reached)  // the reroute is accepted
        XCTAssertEqual(stops, ["C", "N", "B"]); XCTAssertFalse(stops.contains("A")); XCTAssertEqual(reached, 1)
        XCTAssertEqual(StopNumbering.numbers(reached: reached, count: stops.count), [2, 3, 4])  // numbers stay the trip's own
        // a second reroute with nothing new reached changes nothing
        StopNumbering.commit(passed: 0, stops: &stops, reached: &reached)
        XCTAssertEqual(stops, ["C", "N", "B"]); XCTAssertEqual(reached, 1)
    }
}
