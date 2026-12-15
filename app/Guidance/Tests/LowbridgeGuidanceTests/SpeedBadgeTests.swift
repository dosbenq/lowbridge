import XCTest
@testable import LowbridgeGuidance

final class SpeedBadgeTests: XCTestCase {
    func testStyleByCountry() {
        XCTAssertEqual(SpeedBadge.style(country: "US"), .usRectangle)
        XCTAssertEqual(SpeedBadge.style(country: "ca"), .usRectangle)
        for c in ["DE", "IN", "GB", "FR", ""] { XCTAssertEqual(SpeedBadge.style(country: c), .euCircle, c) }
    }

    func testUnknownLimitShowsNothing() {
        XCTAssertNil(SpeedBadge.make(value: nil, unit: nil, conditional: false, country: "US", speed_mps: 20, margin: 5))
        XCTAssertNil(SpeedBadge.make(value: 0, unit: "mph", conditional: false, country: "US", speed_mps: 20, margin: 5))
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
