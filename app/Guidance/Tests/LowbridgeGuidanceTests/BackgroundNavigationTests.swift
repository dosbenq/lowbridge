import XCTest
@testable import LowbridgeGuidance

final class BackgroundNavigationTests: XCTestCase {
    func testConfigWhileNavigatingWhenInUse() {
        let c = BackgroundLocationPolicy.config(navigating: true, freeDrive: false, authorization: .whenInUse)
        XCTAssertEqual(c?.allowsBackgroundUpdates, true)
        XCTAssertEqual(c?.pausesAutomatically, false)
        XCTAssertEqual(c?.showsBackgroundIndicator, true)
        XCTAssertEqual(c?.distanceFilter_m, 0)
    }

    func testNoBackgroundLocationWhenIdleOrDenied() {
        XCTAssertNil(BackgroundLocationPolicy.config(navigating: false, freeDrive: false, authorization: .whenInUse))
        XCTAssertNil(BackgroundLocationPolicy.config(navigating: true, freeDrive: false, authorization: .denied))
        XCTAssertNil(BackgroundLocationPolicy.config(navigating: true, freeDrive: false, authorization: .notDetermined))
        XCTAssertNotNil(BackgroundLocationPolicy.config(navigating: false, freeDrive: true, authorization: .always))
    }

    func testAlwaysIsNeverRequested() {
        for a in [BackgroundLocationPolicy.Authorization.notDetermined, .denied, .whenInUse, .always] {
            XCTAssertFalse(BackgroundLocationPolicy.shouldRequestAlways(a))
        }
        XCTAssertTrue(BackgroundLocationPolicy.shouldRequestWhenInUse(.notDetermined))
        XCTAssertFalse(BackgroundLocationPolicy.shouldRequestWhenInUse(.whenInUse))
    }

    func testDeduper() {
        var d = FixDeduper()
        XCTAssertTrue(d.accept(time: 100))
        XCTAssertFalse(d.accept(time: 100.01))  // the other manager's copy of the same fix
        XCTAssertFalse(d.accept(time: 99))      // stale
        XCTAssertTrue(d.accept(time: 101))
        XCTAssertEqual(d.accepted, 2); XCTAssertEqual(d.dropped, 2)
    }

    func testBackgroundManagerFeedsOnlyOutOfFrontWhileDriving() {
        XCTAssertTrue(BackgroundFeedRule.backgroundManagerFeeds(appActive: false, navigating: true, freeDrive: false))
        XCTAssertFalse(BackgroundFeedRule.backgroundManagerFeeds(appActive: true, navigating: true, freeDrive: false))
        XCTAssertFalse(BackgroundFeedRule.backgroundManagerFeeds(appActive: false, navigating: false, freeDrive: false))
    }

    func testInterruptionDropsPromptsThenResumes() {
        var g = PromptInterruptGate()
        XCTAssertTrue(g.mayPlay())
        XCTAssertEqual(g.handle(.interruptionBegan), .stopSpeaking)
        XCTAssertFalse(g.mayPlay()); XCTAssertFalse(g.mayPlay())
        XCTAssertEqual(g.dropped, 2)
        XCTAssertEqual(g.handle(.interruptionEnded(shouldResume: true)), .reactivateSession)
        XCTAssertTrue(g.mayPlay())
    }

    func testInterruptionEndedWithoutResumeStillAllowsLaterPrompts() {  // a call ends and the system says do not resume: the next turn prompt still plays
        var g = PromptInterruptGate()
        _ = g.handle(.interruptionBegan)
        XCTAssertEqual(g.handle(.interruptionEnded(shouldResume: false)), .none)
        XCTAssertTrue(g.mayPlay())
    }

    func testRouteLostStopsSpeakingAndMediaReset() {
        var g = PromptInterruptGate()
        XCTAssertEqual(g.handle(.routeLost), .stopSpeaking)
        XCTAssertTrue(g.mayPlay())
        _ = g.handle(.interruptionBegan)
        XCTAssertEqual(g.handle(.mediaServicesReset), .reactivateSession)
        XCTAssertTrue(g.mayPlay())
    }

    func testAudioSessionDefinition() {
        XCTAssertEqual(PromptAudioSession.category, "playback")
        XCTAssertEqual(PromptAudioSession.mode, "voicePrompt")
        XCTAssertTrue(PromptAudioSession.options.contains("duckOthers"))
    }

    func testDriveLog() {
        var l = BackgroundDriveLog()
        l.fix(at: 0, inBackground: false); l.fix(at: 1, inBackground: true); l.fix(at: 4.5, inBackground: true)
        l.reroute(); l.prompt(); l.prompt()
        XCTAssertEqual(l.fixes, 3); XCTAssertEqual(l.backgroundFixes, 2); XCTAssertEqual(l.longestGap_s, 3.5, accuracy: 1e-9)
        XCTAssertEqual(l.summary, "fixes=3 background=2 reroutes=1 prompts=2 longestGap=3.5s")
    }
}
