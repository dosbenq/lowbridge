import XCTest
@testable import LowbridgeGuidance

final class VoiceSettingsTests: XCTestCase {
    func defaults() -> UserDefaults {
        let name = "nav14-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!; d.removePersistentDomain(forName: name); return d
    }

    func testDefaults() {
        let s = VoiceSettings.load(defaults())
        XCTAssertEqual(s.volume, 1.0); XCTAssertNil(s.voiceID); XCTAssertTrue(s.muteOnCalls); XCTAssertFalse(s.alertsOnly); XCTAssertEqual(s.units, .auto)
    }

    func testSavedAndLoadedAgain() {
        let d = defaults()
        var s = VoiceSettings(); s.volume = 0.6; s.voiceID = "com.apple.voice.premium.en-US.Zoe"; s.muteOnCalls = false; s.alertsOnly = true; s.units = .km
        s.save(d)
        XCTAssertEqual(VoiceSettings.load(d), s)
        s.voiceID = nil; s.save(d)
        XCTAssertNil(VoiceSettings.load(d).voiceID)
    }

    func testVolumeIsClamped() {
        var s = VoiceSettings(); s.volume = 5; XCTAssertEqual(s.volume, 1.0); s.volume = 0; XCTAssertEqual(s.volume, 0.3)
        let d = defaults(); d.set(-4.0, forKey: VoiceSettings.keys.volume); XCTAssertEqual(VoiceSettings.load(d).volume, 0.3)
    }

    func testUnits() {
        var s = VoiceSettings()
        XCTAssertFalse(s.metric(imperialCountry: true)); XCTAssertTrue(s.metric(imperialCountry: false))
        s.units = .km; XCTAssertTrue(s.metric(imperialCountry: true))
        s.units = .miles; XCTAssertFalse(s.metric(imperialCountry: false))
    }

    func testMetricSpeech() {
        XCTAssertEqual(MetricSpeech.distance(3219), "3 kilometers")
        XCTAssertEqual(MetricSpeech.distance(805), "800 meters")
        XCTAssertEqual(MetricSpeech.distance(1000), "1 kilometer")
        XCTAssertEqual(MetricSpeech.distance(1500), "1.5 kilometers")
        XCTAssertEqual(MetricSpeech.distance(200), "200 meters")
        XCTAssertEqual(MetricSpeech.distance(60), "50 meters")
        XCTAssertEqual(MetricSpeech.distance(5), "50 meters")
    }

    func testPrompterUnitsAndAlertsOnly() {
        var p = VoicePrompter(); p.metric = true
        let a = p.update(route: 1, step: 1, type: "turn", instruction: "Turn left onto Main St", legSpeed: 25, toStep_m: 805)
        XCTAssertEqual(a?.text, "In 800 meters, turn left onto Main St"); XCTAssertEqual(a?.audible, true)
        var q = VoicePrompter(); q.alertsOnly = true
        let b = q.update(route: 1, step: 1, type: "turn", instruction: "Turn left onto Main St", legSpeed: 25, toStep_m: 805)
        XCTAssertEqual(b?.text, "In half a mile, turn left onto Main St"); XCTAssertEqual(b?.audible, false)
        let c = q.update(route: 1, step: 2, type: "arrive", instruction: "You have arrived", legSpeed: 10, toStep_m: 30)
        XCTAssertEqual(c?.audible, true)
    }

    func testVoiceListIsEnglishBestFirst() {
        let all = [VoiceChoice(id: "a", name: "Aria", language: "en-GB", quality: 3), VoiceChoice(id: "b", name: "Sam", language: "en-US", quality: 1),
                   VoiceChoice(id: "c", name: "Zoe", language: "en-US", quality: 3), VoiceChoice(id: "d", name: "Anna", language: "de-DE", quality: 3),
                   VoiceChoice(id: "e", name: "Ava", language: "en-US", quality: 2)]
        XCTAssertEqual(VoiceChoice.english(all).map(\.id), ["c", "e", "b", "a"])
        XCTAssertEqual(all[2].qualityLabel, "Premium")
    }
}

final class SoundModeTests: XCTestCase {
    func testACoachedDriverCanKeepTheSoundsWithoutTheVoice() {
        for level in [DriverLevel.beginner, .newToUS] {
            XCTAssertEqual([SoundMode.voice, .soundsOnly, .off].map { $0.next(level) }, [.soundsOnly, .off, .voice])
            XCTAssertEqual(SoundMode(muted: true, soundsOnly: true, level: level), .soundsOnly)
            XCTAssertEqual(SoundMode(muted: true, soundsOnly: false, level: level), .off)  // muted before there were sounds: stays silent
        }
    }

    func testProficientKeepsItsTwoStates() {
        XCTAssertEqual(SoundMode.voice.next(.proficient), .off); XCTAssertEqual(SoundMode.off.next(.proficient), .voice)
        XCTAssertEqual(SoundMode(muted: true, soundsOnly: true, level: .proficient), .off)
        XCTAssertEqual(SoundMode(muted: false, soundsOnly: true, level: .proficient), .voice)
    }
}
