import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

final class RuleCardsTests: XCTestCase {
    func testEveryCardHasTextAndNeverSaysItIsSafeToGo() {
        XCTAssertEqual(RuleCards.all.count, RuleCard.Topic.allCases.count)
        for c in RuleCards.all + [RuleCards.card(.rightOnRed, inNYC: true)] {
            XCTAssertFalse(c.title.isEmpty); XCTAssertGreaterThan(c.text.count, 30, c.id)
            let t = c.text.lowercased()
            for bad in ["safe to", "it's safe", "is safe", "it's clear", "is clear", "clear to go", "go ahead"] { XCTAssertFalse(t.contains(bad), "\(c.id): \(bad)") }
        }
    }

    func testRightOnRedCardSaysLookForTheSignThenCheckPeopleAndCars() {
        let t = RuleCards.card(.rightOnRed).text
        XCTAssertTrue(t.contains("Look for a NO TURN ON RED sign"))
        XCTAssertTrue(t.contains("people crossing")); XCTAssertTrue(t.contains("cars coming from your left")); XCTAssertTrue(t.hasSuffix("wait for green."))
    }

    func testNewYorkCityWording() {
        XCTAssertEqual(RuleCards.card(.rightOnRed, inNYC: true).text, "In New York City, right on red is not allowed unless a sign says it is. Wait for green.")
        XCTAssertEqual(RuleCards.card(.leftAcross, inNYC: true), RuleCards.card(.leftAcross))  // only right on red has a city variant
    }

    func testSeenIsRemembered() {
        let n = "nd3-\(UUID().uuidString)"; let d = UserDefaults(suiteName: n)!; d.removePersistentDomain(forName: n)
        XCTAssertTrue(RuleCards.seen(d).isEmpty)
        RuleCards.markSeen(.roundabout, d); RuleCards.markSeen(.merge, d); RuleCards.markSeen(.roundabout, d)
        XCTAssertEqual(RuleCards.seen(d), [.roundabout, .merge])
    }

    func w(_ k: RoadWarning.Kind, _ at: Double) -> RoadWarning { RoadWarning(kind: k, at_m: at, location: GeoPoint(latitude: 35.9, longitude: -79.0)) }

    func testSummaryCountsWhatIsOnTheRoute() {
        let steps = [CoachSummary.Step(type: "turn", modifier: "left", at_m: 500, inNYC: false),
                     CoachSummary.Step(type: "turn", modifier: "left", at_m: 900, inNYC: false),
                     CoachSummary.Step(type: "turn", modifier: "right", at_m: 1200, inNYC: false),  // no signal: not listed
                     CoachSummary.Step(type: "roundabout", modifier: nil, at_m: 1500, inNYC: false),
                     CoachSummary.Step(type: "merge", modifier: nil, at_m: 3000, inNYC: false),
                     CoachSummary.Step(type: "off_ramp", modifier: "slight_right", at_m: 4000, inNYC: false),
                     CoachSummary.Step(type: "arrive", modifier: nil, at_m: 5000, inNYC: false)]
        let items = CoachSummary.items(steps: steps, warnings: [w(.schoolZone, 700), w(.railCrossing, 2000)])
        XCTAssertEqual(CoachSummary.sentence(items), "On this route: 2 left turns across traffic, 1 roundabout, 1 highway merge, 1 highway exit, 1 school zone, 1 railroad crossing.")
        XCTAssertEqual(items.map(\.topic), [.leftAcross, .roundabout, .merge, .exit, .schoolZone, .railCrossing])
        let r = CoachSummary.items(steps: [CoachSummary.Step(type: "turn", modifier: "right", at_m: 100, inNYC: true)], warnings: [w(.signals, 110)])
        XCTAssertEqual(r.map(\.phrase), ["1 right turn at a light"]); XCTAssertTrue(r[0].inNYC)
        XCTAssertNil(CoachSummary.sentence([]))
    }

    func testSchoolBusReminderOnWeekdaysOnly() {
        XCTAssertNil(CoachSummary.schoolBusReminder(weekday: 1)); XCTAssertNil(CoachSummary.schoolBusReminder(weekday: 7))
        for d in 2...6 { XCTAssertEqual(CoachSummary.schoolBusReminder(weekday: d), "School buses may be on your route.") }
    }
}
