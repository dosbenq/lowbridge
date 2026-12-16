import XCTest
@testable import LowbridgeGuidance

final class CameraFollowTests: XCTestCase {
    func testStartsFollowing() {
        let c = CameraFollow()
        XCTAssertTrue(c.follows)
        XCTAssertEqual(c.mode, .follow)
    }

    func testGestureSwitchesToFreeAndFixesDoNotFollow() {
        var c = CameraFollow()
        c.gestureBegan(at: 100)
        XCTAssertFalse(c.follows)
        c.gestureEnded(at: 101)
        XCTAssertFalse(c.follows, "stays free after the finger lifts")
        XCTAssertFalse(c.tick(now: 105, speed_mps: 15), "a fix a few seconds later does not snap back")
        XCTAssertFalse(c.follows)
    }

    func testRecenterReturnsToFollow() {
        var c = CameraFollow()
        XCTAssertFalse(c.recenter(), "already following: nothing to ease")
        c.gestureBegan(at: 0)
        XCTAssertTrue(c.recenter())
        XCTAssertTrue(c.follows)
        XCTAssertFalse(c.gestureActive)
    }

    func testAutoRecenterAfterFifteenSecondsWhileMoving() {
        var c = CameraFollow()
        c.gestureBegan(at: 100)
        c.gestureEnded(at: 102)
        XCTAssertFalse(c.tick(now: 116.9, speed_mps: 15))   // 14.9 s since the last touch
        XCTAssertFalse(c.follows)
        XCTAssertTrue(c.tick(now: 117, speed_mps: 15))      // 15 s
        XCTAssertTrue(c.follows)
        XCTAssertFalse(c.tick(now: 130, speed_mps: 15), "only once")
    }

    func testNoAutoRecenterWhileStanding() {
        var c = CameraFollow()
        c.gestureBegan(at: 0)
        c.gestureEnded(at: 1)
        XCTAssertFalse(c.tick(now: 60, speed_mps: 0.2))
        XCTAssertFalse(c.follows)
        XCTAssertTrue(c.tick(now: 61, speed_mps: 8), "moving again: recenter")
    }

    func testNeverMidGesture() {
        var c = CameraFollow()
        c.gestureBegan(at: 0)                                // finger stays down 30 s
        XCTAssertFalse(c.tick(now: 30, speed_mps: 15))
        XCTAssertFalse(c.follows)
        c.gestureEnded(at: 30)
        XCTAssertFalse(c.tick(now: 31, speed_mps: 15), "the 15 s run from the lift, not from the start")
        XCTAssertTrue(c.tick(now: 45, speed_mps: 15))
    }

    func testTouchPushesTheWindow() {
        var c = CameraFollow()
        c.gestureBegan(at: 0)
        c.gestureEnded(at: 1)
        c.touched(at: 10)                                    // a tap or a slow drag in free mode
        XCTAssertFalse(c.tick(now: 20, speed_mps: 15))
        XCTAssertTrue(c.tick(now: 25, speed_mps: 15))
    }

    func testFollowModeIgnoresTick() {
        var c = CameraFollow()
        XCTAssertFalse(c.tick(now: 1000, speed_mps: 15))
        XCTAssertTrue(c.follows)
    }

    func testResetEndsFreeMode() {
        var c = CameraFollow()
        c.gestureBegan(at: 0)
        c.reset()
        XCTAssertEqual(c, CameraFollow())
    }
}
