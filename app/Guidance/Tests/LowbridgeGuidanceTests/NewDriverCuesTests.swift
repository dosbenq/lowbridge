import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

/// The Driving help setting and the New York City outline. What is said is tested in CoachScriptTests, when in MomentCoachTests.
final class NewDriverCuesTests: XCTestCase {
    func defaults() -> UserDefaults {
        let name = "nd1-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!; d.removePersistentDomain(forName: name); return d
    }

    // MARK: ND-1: the setting

    func testProficientIsTheDefaultAndSurvivesRelaunch() {
        let d = defaults()
        XCTAssertEqual(VoiceSettings.load(d).level, .proficient)
        var s = VoiceSettings(); s.level = .beginner; s.save(d)
        XCTAssertEqual(VoiceSettings.load(d).level, .beginner)
        s.level = .newToUS; s.save(d)
        XCTAssertEqual(VoiceSettings.load(d).level, .newToUS)
        d.set("nonsense", forKey: VoiceSettings.keys.level)
        XCTAssertEqual(VoiceSettings.load(d).level, .proficient)
    }

    func testOnlyTheCoachedLevelsCoach() {
        XCTAssertEqual(DriverLevel.allCases.map(\.coaches), [false, true, true])
    }

    func testNewYorkCity() {
        XCTAssertTrue(Coaching.inNewYorkCity(latitude: 40.758, longitude: -73.985))   // Times Square
        XCTAssertTrue(Coaching.inNewYorkCity(latitude: 40.650, longitude: -73.950))   // Brooklyn
        XCTAssertTrue(Coaching.inNewYorkCity(latitude: 40.730, longitude: -73.800))   // Queens
        XCTAssertTrue(Coaching.inNewYorkCity(latitude: 40.840, longitude: -73.870))   // Bronx
        XCTAssertTrue(Coaching.inNewYorkCity(latitude: 40.580, longitude: -74.150))   // Staten Island
        XCTAssertFalse(Coaching.inNewYorkCity(latitude: 40.744, longitude: -74.032))  // Hoboken
        XCTAssertFalse(Coaching.inNewYorkCity(latitude: 40.728, longitude: -74.078))  // Jersey City
        XCTAssertFalse(Coaching.inNewYorkCity(latitude: 40.735, longitude: -74.172))  // Newark
        XCTAssertFalse(Coaching.inNewYorkCity(latitude: 40.931, longitude: -73.899))  // Yonkers
        XCTAssertFalse(Coaching.inNewYorkCity(latitude: 40.730, longitude: -73.640))  // Nassau County
        XCTAssertFalse(Coaching.inNewYorkCity(latitude: 35.994, longitude: -78.899))  // Durham
    }
}
