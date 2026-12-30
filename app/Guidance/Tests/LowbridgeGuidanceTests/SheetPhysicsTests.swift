import XCTest
@testable import LowbridgeGuidance

final class SheetPhysicsTests: XCTestCase {
    let stops = SheetStops(low: 100, mid: 330, full: 700)

    func testStopsKeepTheirOrderAndRoom() {
        XCTAssertEqual([stops.low, stops.mid, stops.full], [100, 330, 700])
        let small = SheetStops(low: 100, mid: 900, full: 500)
        XCTAssertEqual([small.low, small.mid, small.full], [100, 500, 500])
        let tall = SheetStops(low: 600, mid: 650, full: 500)
        XCTAssertEqual([tall.low, tall.mid, tall.full], [500, 500, 500])
    }

    func testStopsCloserThanAThumbAreOne() {
        let s = SheetStops(low: 100, mid: 140, full: 700)
        XCTAssertEqual(s.mid, 100)
        let t = SheetStops(low: 100, mid: 660, full: 700)
        XCTAssertEqual(t.full, 660)
        XCTAssertEqual(SheetStops(low: 100, mid: nil, full: 700).mid, 100)
    }

    func testAFingerMovingUpGrowsTheSheetBeforeItScrollsTheList() {
        let half = SheetPhysics.move(330, up: 50, listAtTop: true, stops: stops)
        XCTAssertEqual(half.height, 380)
        XCTAssertTrue(half.holdsList)
        let top = SheetPhysics.move(690, up: 50, listAtTop: true, stops: stops)
        XCTAssertEqual(top.height, 700)
        XCTAssertTrue(top.holdsList)
        let scrolling = SheetPhysics.move(700, up: 50, listAtTop: true, stops: stops)
        XCTAssertEqual(scrolling.height, 700)
        XCTAssertFalse(scrolling.holdsList)
    }

    func testAFingerMovingDownScrollsTheListBackBeforeItLowersTheSheet() {
        let list = SheetPhysics.move(700, up: -40, listAtTop: false, stops: stops)
        XCTAssertEqual(list.height, 700)
        XCTAssertFalse(list.holdsList)
        let sheet = SheetPhysics.move(700, up: -40, listAtTop: true, stops: stops)
        XCTAssertEqual(sheet.height, 660)
        XCTAssertTrue(sheet.holdsList)
    }

    func testPullingBelowTheLowStopGivesALittleAndNoMore() {
        let a = SheetPhysics.move(110, up: -30, listAtTop: true, stops: stops)
        XCTAssertEqual(a.height, 95, accuracy: 0.001)
        let b = SheetPhysics.move(a.height, up: -20, listAtTop: true, stops: stops)
        XCTAssertEqual(b.height, 90, accuracy: 0.001)
        let c = SheetPhysics.move(b.height, up: -500, listAtTop: true, stops: stops)
        XCTAssertEqual(c.height, 76, accuracy: 0.001)
    }

    func testAReleaseGoesToTheNearestStopOrWhereTheFlickWasGoing() {
        XCTAssertEqual(SheetPhysics.settle(360, velocity: 0, stops: stops), .mid)
        XCTAssertEqual(SheetPhysics.settle(560, velocity: 0, stops: stops), .full)
        XCTAssertEqual(SheetPhysics.settle(360, velocity: 1500, stops: stops), .full)
        XCTAssertEqual(SheetPhysics.settle(360, velocity: -1500, stops: stops), .low)
    }

    func testTappingTheHandle() {
        XCTAssertEqual(SheetPhysics.next(after: .low, stops: stops), .mid)
        XCTAssertEqual(SheetPhysics.next(after: .mid, stops: stops), .full)
        XCTAssertEqual(SheetPhysics.next(after: .full, stops: stops), .mid)
        let noHalf = SheetStops(low: 100, mid: nil, full: 700)
        XCTAssertEqual(SheetPhysics.next(after: .low, stops: noHalf), .full)
    }
}
