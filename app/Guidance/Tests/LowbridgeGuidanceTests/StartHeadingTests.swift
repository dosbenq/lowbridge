import XCTest
@testable import LowbridgeGuidance

final class StartHeadingTests: XCTestCase {
    func testOnlyAMovingCarWithAFreshFixHasOne() {
        XCTAssertEqual(StartHeading.of(course_deg: 90, speed_mps: 12, age_s: 0.5, navigating: false), 90)
        XCTAssertNil(StartHeading.of(course_deg: 90, speed_mps: 1.4, age_s: 0.5, navigating: false), "walking to the car")
        XCTAssertEqual(StartHeading.of(course_deg: 90, speed_mps: 1.4, age_s: 0.5, navigating: true), 90, "crawling on a drive")
        XCTAssertNil(StartHeading.of(course_deg: 90, speed_mps: 0.2, age_s: 0.5, navigating: true), "stopped")
        XCTAssertNil(StartHeading.of(course_deg: -1, speed_mps: 12, age_s: 0.5, navigating: true), "no course")
        XCTAssertNil(StartHeading.of(course_deg: 90, speed_mps: 12, age_s: 30, navigating: false), "old fix")
    }
}
