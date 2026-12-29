import XCTest
@testable import LowbridgeGuidance

final class SpeedBadgeTests: XCTestCase {
    func testStyleByCountry() {
        XCTAssertEqual(SpeedBadge.style(country: "US"), .usRectangle)
        XCTAssertEqual(SpeedBadge.style(country: "ca"), .usRectangle)
        for c in ["DE", "IN", "GB", "FR", ""] { XCTAssertEqual(SpeedBadge.style(country: c), .euCircle, c) }
    }

    func testUnknownLimitShowsTheSpeedAlone() throws {
        for value in [Int?.none, 0] {
            let b = try XCTUnwrap(SpeedBadge.make(value: value, unit: nil, conditional: true, country: "US", speed_mps: 40, margin: 0, inferred: true))
            XCTAssertNil(b.limit)
            XCTAssertEqual(b.speed, 89)
            XCTAssertEqual(b.unit, "mph")
            XCTAssertFalse(b.over)  // never over a limit nobody knows
            XCTAssertFalse(b.conditional)
            XCTAssertFalse(b.inferred)
        }
        XCTAssertEqual(SpeedBadge.make(value: nil, unit: nil, conditional: false, country: "DE", speed_mps: 10, margin: 5)?.unit, "km/h")
        XCTAssertNil(SpeedBadge.make(value: nil, unit: nil, conditional: false, country: "US", speed_mps: -1, margin: 5))  // neither: nothing
        XCTAssertNil(SpeedBadge.make(value: nil, unit: nil, conditional: false, country: "US", speed_mps: nil, margin: 5))
    }

    func testLostGPSKeepsTheSignAndDropsTheSpeed() throws {
        let b = try XCTUnwrap(SpeedBadge.make(value: 45, unit: "mph", conditional: false, country: "US", speed_mps: 30, margin: 5))
        XCTAssertTrue(b.over)
        let lost = try XCTUnwrap(b.withoutSpeed())
        XCTAssertEqual(lost.limit, 45)
        XCTAssertNil(lost.speed)
        XCTAssertFalse(lost.over)
        XCTAssertNil(try XCTUnwrap(SpeedBadge.make(value: nil, unit: nil, conditional: false, country: "US", speed_mps: 30, margin: 5)).withoutSpeed())
    }

    func testOverByMargin() throws {
        func badge(_ mps: Double?, margin: Int = 5) throws -> SpeedBadge {
            try XCTUnwrap(SpeedBadge.make(value: 45, unit: "mph", conditional: false, country: "US", speed_mps: mps, margin: margin))
        }
        XCTAssertEqual(try badge(20.0).speed, 45)       // 44.7 mph
        XCTAssertFalse(try badge(20.0).over)
        XCTAssertFalse(try badge(22.35).over)           // 50 mph: exactly the margin
        XCTAssertTrue(try badge(22.6).over)             // 50.6 -> 51 mph
        XCTAssertTrue(try badge(20.5, margin: 0).over)  // 45.9 -> 46
        XCTAssertNil(try badge(-1).speed)               // CoreLocation: unknown
        XCTAssertFalse(try badge(-1).over)
        XCTAssertNil(try badge(nil).speed)
    }

    func testKmhAndConditional() throws {
        let b = try XCTUnwrap(SpeedBadge.make(value: 50, unit: "km/h", conditional: true, country: "DE", speed_mps: 15, margin: 5))
        XCTAssertEqual(b.speed, 54)  // 54 km/h
        XCTAssertFalse(b.over)
        XCTAssertTrue(b.conditional)
        XCTAssertEqual(b.style, .euCircle)
    }
}
