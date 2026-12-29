import XCTest
@testable import LowbridgeGuidance

final class CurbNoteTests: XCTestCase {
    func testSaysWhatItCostsInWholeMinutes() {
        XCTAssertEqual(CurbNote.text(extra_s: 20), "Arrives on your side of the street · about the same time")
        XCTAssertEqual(CurbNote.text(extra_s: 75), "Arrives on your side of the street · 1 min longer")
        XCTAssertEqual(CurbNote.text(extra_s: 110), "Arrives on your side of the street · 2 min longer")
    }
}
