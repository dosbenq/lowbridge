import XCTest
@testable import LowbridgeGuidance

final class CurbArrivalNoteTests: XCTestCase {
    func testSaysWhatItCostsInWholeMinutes() {
        XCTAssertEqual(CurbArrivalNote.text(extra_s: 20), "Arrives on your side of the street · about the same time")
        XCTAssertEqual(CurbArrivalNote.text(extra_s: 75), "Arrives on your side of the street · 1 min longer")
        XCTAssertEqual(CurbArrivalNote.text(extra_s: 110), "Arrives on your side of the street · 2 min longer")
    }
}
