import XCTest
@testable import LowbridgeGuidance

final class DriveSlotTests: XCTestCase {
    private func pick(_ w: Set<DriveSlot.Card>, toTurn_m: Double = 2000, speed_mps: Double = 13, lookUp: Bool = false, offRoute: Bool = false,
                      warningStays: Bool = true) -> DriveSlot.Shown {
        DriveSlot.pick(w, toTurn_m: toTurn_m, speed_mps: speed_mps, lookUp: lookUp, offRoute: offRoute, warningStays: warningStays)
    }

    func testOneCardAndAWarningItWouldHide() {
        XCTAssertEqual(pick([.moveLanes, .slowDown, .warning, .signal]), .init(card: .moveLanes, line: .slowDown))
        XCTAssertEqual(pick([.checks, .warning]), .init(card: .checks, line: .warning))
        XCTAssertEqual(pick([.coach, .weather, .fasterRoute]), .init(card: .coach, line: .weather))
        XCTAssertEqual(pick([.slowDown, .warning]), .init(card: .slowDown), "two warnings: the first only")
    }

    func testTheSetOffCardDoesNotHideAWarning() {
        XCTAssertEqual(pick([.setOff, .slowDown, .warning]), .init(card: .setOff, line: .slowDown))
        XCTAssertEqual(pick([.setOff, .warning]), .init(card: .setOff, line: .warning))
    }

    func testAMinorWarningDoesNotStandUnderACard() {
        XCTAssertEqual(pick([.coach, .warning], warningStays: false), .init(card: .coach))
        XCTAssertEqual(pick([.coach, .warning, .weather], warningStays: false), .init(card: .coach, line: .weather))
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
