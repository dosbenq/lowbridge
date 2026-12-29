import XCTest
@testable import LowbridgeGuidance

/// Long road names on the driving header, written as their signs write them.
final class RoadNameTests: XCTestCase {
    func testALongNameReadsAsItsSignDoes() {
        XCTAssertEqual(RoadName.onCard("South Jean Baptiste Point DuSable Lake Shore Drive"), "S DuSable Lake Shore Dr")
        XCTAssertEqual(RoadName.onCard("Martin Luther King Junior Parkway"), "MLK Jr Pkwy")
        XCTAssertEqual(RoadName.onCard("West Cornwallis Memorial Boulevard North"), "W Cornwallis Mem Blvd N")
        XCTAssertEqual(RoadName.onCard("Northwest Maynard Crossing Boulevard"), "NW Maynard Crossing Blvd")
    }

    func testAShortNameStaysSpelledOut() {
        XCTAssertEqual(RoadName.onCard("West Main Street"), "West Main Street")
        XCTAssertEqual(RoadName.onCard("Coach K Highway"), "Coach K Highway")
    }

    func testADirectionThatIsTheNameStays() {
        XCTAssertEqual(RoadName.onCard("North Carolina Veterans Memorial Highway"), "North Carolina Veterans Mem Hwy")
        XCTAssertEqual(RoadName.onCard("South Street / Old Chapel Hill Road"), "South St / Old Chapel Hill Rd")
    }
}
