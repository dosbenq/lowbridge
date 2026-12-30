import XCTest
@testable import LowbridgeGuidance

final class ArrivalStopTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 0)
    private func fix(_ s: inout ArrivalStop, route: Int = 1, atEnd: Bool = true, usable: Bool = true, speed: Double, from: Double, after: Double = 0) -> Bool {
        s.latches(route: route, atEnd: atEnd, usable: usable, speed_mps: speed, fromEnd_m: from, at: t.addingTimeInterval(after))
    }

    func testWaitsForTheCarToStop() {
        var s = ArrivalStop()
        XCTAssertFalse(fix(&s, atEnd: false, speed: 0, from: 200), "not there yet")
        XCTAssertFalse(fix(&s, speed: 9, from: 18))
        XCTAssertFalse(fix(&s, speed: 5, from: 8, after: 1))
        XCTAssertTrue(fix(&s, speed: 1, from: 4, after: 3))
    }

    func testLetsGoOfACarThatDrivesOnOrCreeps() {
        var s = ArrivalStop()
        XCTAssertFalse(fix(&s, speed: 12, from: 15))
        XCTAssertFalse(fix(&s, atEnd: false, speed: 12, from: 30, after: 2))
        XCTAssertTrue(fix(&s, atEnd: false, speed: 12, from: 46, after: 3), "30 m past the closest point")
        var q = ArrivalStop()
        XCTAssertFalse(fix(&q, speed: 3, from: 15))
        XCTAssertTrue(fix(&q, speed: 3, from: 10, after: 20))
    }

    func testAnEstimateOrANewRouteDoesNotCount() {
        var s = ArrivalStop()
        XCTAssertFalse(fix(&s, speed: 9, from: 15))
        XCTAssertFalse(fix(&s, usable: false, speed: 0, from: 15, after: 1))
        XCTAssertFalse(fix(&s, route: 2, atEnd: false, speed: 0, from: 500, after: 2))
    }
}

final class DriveSlotTests: XCTestCase {
    private func pick(_ w: Set<DriveSlot.Card>, toTurn_m: Double = 2000, speed_mps: Double = 13, lookUp: Bool = false, offRoute: Bool = false,
                      warningStays: Bool = true, others: Int = 0) -> DriveSlot.Shown {
        DriveSlot.pick(w, toTurn_m: toTurn_m, speed_mps: speed_mps, lookUp: lookUp, offRoute: offRoute, warningStays: warningStays, others: others)
    }

    func testOneCardAndAWarningItWouldHide() {
        XCTAssertEqual(pick([.moveLanes, .slowDown, .warning, .signal]), .init(card: .moveLanes, lines: [.slowDown, .warning]))
        XCTAssertEqual(pick([.checks, .warning]), .init(card: .checks, lines: [.warning]))
        XCTAssertEqual(pick([.coach, .weather, .fasterRoute]), .init(card: .coach, lines: [.weather]))
        XCTAssertEqual(pick([.slowDown, .warning]), .init(card: .slowDown, lines: [.warning]), "two warnings: both")
    }

    func testCoachingGivesWayToTwoWarnings() {
        XCTAssertEqual(pick([.coach, .warning, .weather]), .init(card: .warning, lines: [.weather]))
        XCTAssertEqual(pick([.coach, .warning], others: 1), .init(card: .warning))
        XCTAssertEqual(pick([.coach, .warning]), .init(card: .coach, lines: [.warning]), "one warning fits under the words")
        XCTAssertEqual(pick([.checks, .warning, .weather]), .init(card: .checks, lines: [.warning, .weather]), "the checks are actions")
    }

    func testTheSetOffCardDoesNotHideAWarning() {
        XCTAssertEqual(pick([.setOff, .slowDown, .warning]), .init(card: .setOff, lines: [.slowDown, .warning]))
        XCTAssertEqual(pick([.setOff, .warning]), .init(card: .setOff, lines: [.warning]))
    }

    func testAMinorWarningDoesNotStandUnderACard() {
        XCTAssertEqual(pick([.coach, .warning], warningStays: false), .init(card: .coach))
        XCTAssertEqual(pick([.coach, .warning, .weather], warningStays: false), .init(card: .coach, lines: [.weather]))
        XCTAssertEqual(pick([.warning], warningStays: false), .init(card: .warning), "with nothing above it, it has the card")
    }

    func testOffersWaitForAQuietStretch() {
        XCTAssertEqual(pick([.fasterRoute, .signal]), .init(card: .fasterRoute))
        XCTAssertEqual(pick([.fasterRoute, .signal], toTurn_m: 400), .init(card: .signal))
        XCTAssertEqual(pick([.fasterRoute], toTurn_m: 800, speed_mps: 31), .init(), "a highway turn 26 s away")
        XCTAssertEqual(pick([.fasterRoute], toTurn_m: 1000, speed_mps: 31), .init(card: .fasterRoute))
        XCTAssertEqual(pick([.fasterRoute, .warning]), .init(card: .warning), "an offer never stands beside a warning")
        XCTAssertEqual(pick([.fasterRoute, .weather]), .init(card: .fasterRoute), "spoken and short-lived: the weather waits")
    }

    func testTheLookLineCoversTheLight() {
        XCTAssertEqual(pick([.signal], lookUp: true), .init())
        XCTAssertEqual(pick([.signal, .fasterRoute], lookUp: true), .init())
    }

    func testNothingOffTheRoute() {
        XCTAssertEqual(pick([.checks, .warning], offRoute: true), .init())
    }
}
