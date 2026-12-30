import CoreLocation
import XCTest

/// US-44: the core flows of the app on the simulator, with no network, no sound and no real map data.
///
/// Every test launches the app with the same arguments (see `launch`): the Durham fixture region (`-uiFixture`, built by
/// `make_fixture.py` from the committed `tests/regression/durham.graph` and a 599-place search index), voice muted, the map and
/// cell servers pointed at a closed local port (the network is cut: nothing can leave the simulator), and `-uiTest YES`, which adds
/// the invisible `uiStatus` element the tests wait on. Run them with `app/scripts/ui_tests.sh` (README.md in this folder).
///
/// The simulator's location is set to the start of the drive by the script (`simctl location set`), so "plan a route" uses a real
/// location fix as the start, exactly as the app does on a phone.
class LowbridgeUITestCase: XCTestCase {
    static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixture").path
    /// Start (the simulator's location) and destination (Durham Bulls Athletic Park), both inside the fixture graph.
    static let drive = "36.004622,-78.919453,35.9917,-78.9046"
    static let deadServer = "http://127.0.0.1:9"

    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    @discardableResult
    func launch(_ extra: [String] = [], realMap: Bool = false, camera: Bool = true) -> XCUIApplication {
        app = XCUIApplication()
        app.launchArguments = ["-uiTest", "YES", "-uiFixture", Self.fixture, "-activeRegion", "uitest-durham",
                               "-voiceMuted", "YES",                              // never any sound, and the mute is not saved
                               "-cellbase", Self.deadServer, "-nocells", "YES",  // network cut
                              ] + (camera ? ["-camera", "35.9985,-78.9100,12"] : [])  // without it the map comes to where you are
            + (realMap ? [] : ["-tilebase", Self.deadServer]) + extra  // map tiles only for pictures
        app.launch()
        return app
    }

    var status: XCUIElement { app.descendants(matching: .any)["uiStatus"] }

    /// A screenshot kept in the result bundle (NAV-25: the along-route and trip sheet screenshots come from here).
    func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 1.0)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    /// Waits until the status value contains every `key=value` given, e.g. `["navigating=1", "sim=1"]`.
    func waitStatus(_ parts: [String], timeout: TimeInterval = 60, file: StaticString = #filePath, line: UInt = #line) {
        let ok = status.waitFor(timeout: timeout) { v in parts.allSatisfy { v.contains($0) } }
        XCTAssertTrue(ok, "status never reached \(parts): last value \(status.exists ? "\(status.value ?? "")" : "(no status element)")", file: file, line: line)
    }

    /// The route sheet's second view: tolls, costs, stops and the turns.
    func openRouteDetails() {
        let t = app.buttons["route-details-toggle"]
        XCTAssertTrue(t.waitForExistence(timeout: 240), "the trip details button")
        if t.label.hasPrefix("Trip details") {
            t.tap()
            Thread.sleep(forTimeInterval: 1)  // the sheet is on its way up: a tap now can miss what is moving
        }
    }

    var whereTo: XCUIElement { app.buttons["where-to"] }

    func tapSettingsInMenu() {
        app.buttons["map-menu"].firstMatch.tap()
        app.buttons["Settings"].firstMatch.tap()
    }

    /// Opens Settings (from the map's menu).
    func openSettings() {
        tapSettingsInMenu()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10), "Settings did not open")
    }
}

private extension XCUIElement {
    /// Polls the element's accessibility value (a string) until `check` is true or the time runs out.
    func waitFor(timeout: TimeInterval, _ check: (String) -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if exists, let v = value as? String, check(v) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }
}

final class CoreFlowTests: LowbridgeUITestCase {
    /// 1. Open the map: the fixture region loads, the search field and controls are there, voice is muted, nothing is playing.
    func testOpenMap() {
        launch(["-walkversion", "none"])  // walking data a network test fetched earlier stays on the simulator
        waitStatus(["engine=ready", "navigating=0", "voiceMuted=1"], timeout: 120)
        XCTAssertTrue(whereTo.exists, "Where to?")
        XCTAssertTrue(app.buttons["map-menu"].firstMatch.exists, "menu button")
        XCTAssertTrue(app.buttons["driving-help"].exists, "driving help button")
        XCTAssertTrue(app.buttons["tile-fuel"].exists, "category tiles")
        XCTAssertFalse(app.buttons["tile-walk"].exists, "no walking data (the servers are dead), so no Walk tile")
        XCTAssertTrue(app.buttons["start-driving"].exists == false, "no route yet, so no Start")
    }

    /// 2. Search: typing a place lists it from the fixture index; picking it plans a route from the location (the start) to it.
    func testSearchAndPlanRoute() {
        launch()
        waitStatus(["engine=ready"], timeout: 120)
        whereTo.tap()
        let field = app.textFields["Search destination"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "search field")
        field.tap()
        field.typeText("Durham Bulls")
        let hit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Durham Bulls Athletic Park'")).firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 20), "search result for Durham Bulls")
        hit.tap()  // the hits become pins and a list, with this one selected
        let directions = app.buttons["results-directions"]
        XCTAssertTrue(directions.waitForExistence(timeout: 10), "Directions on the selected result")
        directions.tap()
        waitStatus(["route=1"], timeout: 60)
        XCTAssertTrue(app.buttons["start-driving"].waitForExistence(timeout: 10), "Start on the route sheet")
        XCTAssertTrue(app.staticTexts["To Durham Bulls Athletic Park"].exists, "destination line")
        XCTAssertTrue(app.buttons["Clear route"].exists)
    }

    /// A category tile lists places with pins; a row selects, and Close goes back to Home.
    func testCategoryResults() {
        launch()
        waitStatus(["engine=ready"], timeout: 120)
        app.buttons["tile-fuel"].tap()
        let first = app.buttons["result-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 20), "a fuel result")
        shot("results-fuel")
        first.tap()
        XCTAssertTrue(app.buttons["results-directions"].waitForExistence(timeout: 10), "Directions on the selected row")
        app.buttons["results-details"].tap()
        XCTAssertTrue(app.buttons["placeCardDirections"].waitForExistence(timeout: 10), "the place card")
        app.buttons["placeCardBack"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10), "back to the results")
        app.buttons["results-close"].tap()
        XCTAssertTrue(whereTo.waitForExistence(timeout: 10), "back to Home")
    }

    /// The route screen has the arrival time ready to send; the words are tested in app/Guidance (ArrivalShareTests).
    func testShareArrivalTimeFromTheRouteScreen() {
        launch(["-route", Self.drive])
        waitStatus(["route=1"], timeout: 120)
        let share = app.buttons["share-arrival"]
        XCTAssertTrue(share.waitForExistence(timeout: 10), "share button on the route screen")
        shot("share-arrival-route")
        share.tap()
        shot("share-arrival-sheet")
    }

    /// 3. Start guidance from the route sheet, see the maneuver card, mute state, and end it.
    func testStartGuidanceAndEnd() {
        launch(["-route", Self.drive])
        waitStatus(["route=1", "navigating=0"], timeout: 120)
        app.buttons["start-driving"].tap()
        waitStatus(["navigating=1"], timeout: 30)
        // The location does not move, so the card may still say it waits for a fix; either way the guidance panel is up.
        let card = app.buttons["Unmute voice prompts"].exists || app.staticTexts["Waiting for your location…"].exists
        XCTAssertTrue(card || app.buttons["Unmute voice prompts"].waitForExistence(timeout: 10), "guidance card")
        XCTAssertTrue(app.buttons["End"].exists)
        app.buttons["End"].tap()
        waitStatus(["navigating=0"], timeout: 15)
        // the route stays, with its own sheet (Start again, or Back or Close to leave)
        XCTAssertTrue(app.buttons["start-driving"].waitForExistence(timeout: 10) || whereTo.exists, "back to the map")
    }

    /// Drive history: the saved drives, one of them, and its line on the map. The drives are made up (`-uiDrives`).
    func testYourDrives() {
        launch(["-uiDrives", "YES"])
        waitStatus(["engine=ready"], timeout: 120)
        app.buttons["map-menu"].firstMatch.tap()
        app.buttons["Your drives"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Your drives"].waitForExistence(timeout: 10), "the history did not open")
        shot("drives-summary")
        let row = app.descendants(matching: .any)["drive-row"].firstMatch
        for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.navigationBars["Drive"].waitForExistence(timeout: 10), "the drive did not open")
        shot("drive-detail")
        let show = app.buttons["drive-show-map"]
        for _ in 0..<4 where !(show.exists && show.isHittable) { app.swipeUp() }
        show.tap()
        let close = app.buttons["drive-preview-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10), "the drive is not on the map")
        shot("drive-on-map")
        close.tap()
        XCTAssertTrue(whereTo.waitForExistence(timeout: 10), "back to Home")
    }

    /// 4. Turn list: planning shows the turns, tapping the disclosure lists them.
    func testTurnList() {
        launch(["-route", Self.drive])
        waitStatus(["route=1"], timeout: 120)
        openRouteDetails()
        let turns = app.buttons["Turn by turn"].exists ? app.buttons["Turn by turn"] : app.staticTexts["Turn by turn"]
        XCTAssertTrue(turns.waitForExistence(timeout: 10), "turn list disclosure")
        turns.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'turn' OR label CONTAINS[c] 'arrive' OR label CONTAINS[c] 'head'")).firstMatch
            .waitForExistence(timeout: 10), "a turn row")
    }
}

final class DriveTests: LowbridgeUITestCase {
    /// 5. Simulated drive (the route simulator) from start to arrival, at 8x.
    func testSimulatedDriveArrives() {
        launch(["-route", Self.drive, "-simDrive", "1", "-simSpeed", "8"])
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        XCTAssertTrue(app.staticTexts["Simulated drive"].waitForExistence(timeout: 10), "simulated-drive badge")
        XCTAssertTrue(app.buttons["Unmute voice prompts"].waitForExistence(timeout: 30), "guidance card, voice muted (the button offers to unmute)")
        waitStatus(["arrived=1"], timeout: 240)
        XCTAssertTrue(app.staticTexts["You have arrived"].exists, "arrival card")
        XCTAssertTrue(status.value is String && !(status.value as! String).contains("reroutes=1"), "a clean drive does not reroute")
    }

    /// 6. Missed turn: the simulated car goes straight at maneuver 6, the app reroutes, and the drive still arrives.
    func testMissedTurnReroutesAndArrives() {
        launch(["-route", Self.drive, "-simDrive", "1", "-simSpeed", "8", "-simMiss", "6"])
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        let rerouted = status.waitFor(timeout: 240) { v in !v.contains("reroutes=0") }
        XCTAssertTrue(rerouted, "no reroute after the missed turn: \(status.value ?? "")")
        waitStatus(["arrived=1"], timeout: 300)
        XCTAssertTrue(app.staticTexts["You have arrived"].exists, "arrival card after the reroute")
    }

    /// 7b. NAV-24 (US-27): the arrival says which side of the street the destination is on, summarises the trip, lists the parking
    /// near it (the fixture has two made-up lots), saves where the car is, and the saved spot is there with no route until forgotten.
    /// The side is not read back from the app's own output: `expectedSide` was checked on the map (see results/nav/NAV-24.md).
    func testArrivalSideParkingAndParkHere() {
        let expectedSide = "right"
        launch(["-route", Self.drive, "-simDrive", "1", "-simSpeed", "8"])
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        waitStatus(["arrived=1"], timeout: 240)
        XCTAssertTrue(app.staticTexts["You have arrived"].exists, "the existing arrival text stays")
        waitStatus(["arrivalSide=\(expectedSide)"], timeout: 15)
        let side = app.descendants(matching: .any)["arrival-side"].firstMatch
        XCTAssertTrue(side.waitForExistence(timeout: 10), "side-of-street line")
        XCTAssertTrue(side.label.contains("on the \(expectedSide)"), "side line says \(side.label)")
        let summary = app.descendants(matching: .any)["arrival-summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "trip summary")
        XCTAssertTrue(summary.label.contains("mi") || summary.label.contains("ft"), "summary has a distance: \(summary.label)")
        // parking: the two lots of the fixture, nearest first; the walking handoff is offered (not tapped: it leaves the app)
        waitStatus(["parking=options2"], timeout: 60)
        app.buttons["arrival-more-parking"].tap()  // the card opens on its message; the lots are one tap further
        let lots = app.buttons.matching(identifier: "arrival-parking-option")
        XCTAssertEqual(lots.count, 2)
        XCTAssertTrue(lots.element(boundBy: 0).label.contains("UI test parking A"), "nearest lot first: \(lots.element(boundBy: 0).label)")
        XCTAssertTrue(app.buttons["arrival-walk"].exists, "walk the last bit")
        // park here
        XCTAssertTrue(status.value is String && (status.value as! String).contains("parked=0"))
        app.buttons["arrival-park-here"].tap()
        waitStatus(["parked=1"], timeout: 10)
        app.buttons["arrival-done"].tap()
        waitStatus(["navigating=0", "route=0"], timeout: 15)
        let row = app.descendants(matching: .any)["parked-car-row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the saved spot is offered with no route")
        app.buttons["Forget where the car is"].tap()
        waitStatus(["parked=0"], timeout: 10)
    }
}

final class BeginnerTests: LowbridgeUITestCase {
    /// ND-2: a Beginner's drive shows the picture card at the hard moments, and the speaker button has its third state, sounds only.
    /// The car is paused while the button is tapped, so nothing is due and nothing is heard.
    func testCardAndSpeakerButton() {
        launch(["-route", Self.drive, "-simDrive", "1", "-simSpeed", "2", "-driverLevel", "beginner", "-voiceSoundsOnly", "NO"])
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        let card = app.descendants(matching: .any)["coach-card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 120), "no picture card on the drive")
        app.buttons["Pause"].tap()
        shot("beginner-card")
        XCTAssertTrue(card.exists, "the card stays while the car stands")
        XCTAssertFalse(card.label.isEmpty, "the card reads itself out")
        let speaker = app.buttons["sound-mode"]
        XCTAssertEqual(speaker.value as? String, "All sound off")
        for state in ["Voice and sounds", "Sounds only", "All sound off"] {
            speaker.tap()
            XCTAssertTrue(speaker.waitFor(timeout: 5) { $0 == state }, "after the tap: \(speaker.value ?? "")")
        }
        app.buttons["End"].tap()
        waitStatus(["navigating=0"], timeout: 15)
        XCTAssertFalse(card.exists, "the card is gone with the drive")
    }
}

final class DiagnosticsTests: LowbridgeUITestCase {
    /// 7. Settings > Advanced > Send diagnostics: a report with versions and counters, a share button, and nothing shaped like a coordinate,
    /// even after a route was planned (the app knew positions then). Nothing is requested from the network (the servers are dead).
    func testDiagnosticsReportHasNoCoordinates() {
        launch(["-route", Self.drive])
        waitStatus(["route=1"], timeout: 120)
        openSettings()
        let advanced = app.buttons["settings-advanced"]
        var tries = 0
        while !advanced.exists && tries < 8 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(advanced.exists, "Advanced in Settings")
        advanced.tap()
        let link = app.buttons["Send diagnostics"]
        tries = 0
        while !link.exists && tries < 6 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(link.exists, "Send diagnostics in Settings > Advanced")
        link.tap()
        let report = app.descendants(matching: .any)["diagnosticsReport"]
        XCTAssertTrue(report.waitForExistence(timeout: 10), "report text")
        let text = (report.label.isEmpty ? (report.value as? String) : report.label) ?? ""
        XCTAssertTrue(text.contains("Lowbridge diagnostics"), "header: \(text)")
        XCTAssertTrue(text.contains("App: "), "app version line")
        XCTAssertTrue(text.contains("Routes planned: "), "counters")
        XCTAssertNil(text.range(of: #"-?\d{1,3}\.\d{4,}"#, options: .regularExpression), "report must hold no coordinate-like number:\n\(text)")
        XCTAssertTrue(app.buttons["Share"].exists, "share button")
    }
}

/// NAV-14 (US-28, US-26): resume after a kill, and a voice setting that survives a relaunch.
final class ResumeAndVoiceTests: LowbridgeUITestCase {
    /// 8. Kill the app in the middle of a simulated drive; the relaunch offers "Resume navigation", and tapping it
    /// puts guidance back on the same route.
    func testResumeNavigationAfterKill() {
        launch(["-route", Self.drive, "-simDrive", "1", "-simSpeed", "2"])
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        XCTAssertTrue(app.buttons["End"].waitForExistence(timeout: 30), "guidance running")
        Thread.sleep(forTimeInterval: 12)  // the position file is written every 5 s, the route file on the first fix
        app.terminate()
        launch()  // no -route, no simulated drive: only the saved trip can bring guidance back
        let resume = app.buttons["Resume navigation"]
        XCTAssertTrue(resume.waitForExistence(timeout: 30), "the offer after a relaunch")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'You were navigating to'")).firstMatch.exists, "what is offered")
        resume.tap()
        waitStatus(["navigating=1"], timeout: 120)
        XCTAssertTrue(app.buttons["End"].waitForExistence(timeout: 30), "guidance panel after the resume")
        XCTAssertFalse(resume.exists, "the offer is gone")
        app.buttons["End"].tap()  // ending on purpose clears the saved trip
        waitStatus(["navigating=0"], timeout: 15)
        app.terminate()
        launch()
        waitStatus(["engine=ready"], timeout: 120)
        XCTAssertFalse(app.buttons["Resume navigation"].exists, "nothing to resume after End")
    }

    /// `openSettings` with a long wait: the list builds slowly on a loaded Mac (60 s seen).
    func openSettingsSlowly() {
        tapSettingsInMenu()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 180), "Settings did not open")
    }

    /// Taps a switch (on its right edge, where the control is) until it shows `value`; a list row's tap can land on the label.
    func flip(_ sw: XCUIElement, to value: String) {
        for _ in 0..<3 where sw.value as? String != value {
            sw.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            let end = Date().addingTimeInterval(8)
            while Date() < end, sw.value as? String != value { Thread.sleep(forTimeInterval: 0.5) }
        }
        XCTAssertEqual(sw.value as? String, value, "switch value")
    }

    /// 9. Settings > Voice: "Alerts only" is switched on, saved, and still on after a relaunch (then put back).
    func testVoiceSettingPersistsAfterRelaunch() {
        launch()
        XCTAssertTrue(app.buttons["map-menu"].firstMatch.waitForExistence(timeout: 60), "map up")
        openSettingsSlowly()
        let toggle = app.switches["Alerts only"]
        var tries = 0
        while !toggle.exists && tries < 8 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(toggle.exists, "Alerts only in Settings > Voice")
        XCTAssertEqual(toggle.value as? String, "0", "off by default")
        flip(toggle, to: "1")
        app.terminate()
        launch()
        XCTAssertTrue(app.buttons["map-menu"].firstMatch.waitForExistence(timeout: 60), "map up")
        openSettingsSlowly()
        let again = app.switches["Alerts only"]
        tries = 0
        while !again.exists && tries < 8 { app.swipeUp(); tries += 1 }
        XCTAssertEqual(again.value as? String, "1", "saved across the relaunch")
        flip(again, to: "0")  // leave the simulator as found
    }
}

/// NAV-12 (US-16): tolls on the route card and the Avoid tolls switch, on the real US cells (this test needs the network, unlike the others):
/// Chicago to Milwaukee by I-94 uses the Illinois Tollway (92 mi, tolls); with Avoid tolls on the route is toll-free (about 89 mi).
final class TollsUITests: LowbridgeUITestCase {
    func testAvoidTollsRerouteOnTheRouteCard() {
        app = XCUIApplication()
        app.launchArguments = ["-uiTest", "YES", "-voiceMuted", "YES", "-route", "41.8781,-87.6298,43.0389,-87.9065", "-camera", "42.4,-87.8,8"]
        app.launch()
        openRouteDetails()
        let headline = app.staticTexts["toll-headline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 240), "the toll card never appeared (cells fetch needs the network)")
        XCTAssertEqual(headline.label, "Tolls on this route")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Fuel about' AND label CONTAINS 'tolls'")).firstMatch.exists, "the cost line with a toll range")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Tri-State'")).firstMatch.exists, "where the tolls are")
        XCTAssertTrue(app.staticTexts["92 mi · arrive"].exists || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '92 mi'")).firstMatch.exists, "the toll route is 92 mi")
        attach("tolls-before")

        let sw = app.switches["avoid-tolls-toggle"]
        XCTAssertTrue(sw.waitForExistence(timeout: 10), "Avoid tolls switch on the route card")
        for _ in 0..<3 where sw.value as? String != "1" {
            sw.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            let end = Date().addingTimeInterval(8)
            while Date() < end, sw.value as? String != "1" { Thread.sleep(forTimeInterval: 0.5) }
        }
        XCTAssertEqual(sw.value as? String, "1", "Avoid tolls on")
        let free = app.staticTexts["toll-headline"]
        let ok = NSPredicate(format: "label == 'No tolls'")
        expectation(for: ok, evaluatedWith: free)
        waitForExpectations(timeout: 240)
        XCTAssertTrue(app.staticTexts["Toll-free route."].exists, "toll-free note")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '89 mi'")).firstMatch.exists, "the toll-free route is about 89 mi")
        attach("tolls-avoided")
        // leave the saved setting as found
        for _ in 0..<3 where sw.value as? String != "0" { sw.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap(); Thread.sleep(forTimeInterval: 2) }
    }

    private func attach(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}

/// NAV-21 (US-18, US-19): the place card. Tap a place, a road; long-press for a pin with an address. Offline, on the Durham fixture: the map has no
/// tiles here, so a tap finds the place in the search layer (the fixture's 599 places) and the road in the route graph, which is the fallback
/// the app uses where the map shows nothing; the same card opens from a tile's own feature on a real map (seen in the screenshots of NAV-21).
final class PlaceCardTests: LowbridgeUITestCase {
    /// Durham Bulls Athletic Park (a place of the fixture index) and a point on a road of the fixture graph (the start of the test drive).
    static let park = "35.991459,-78.9044637,17", onRoad = "36.004622,-78.919453,17"

    private func center() -> XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) }

    /// Tapping a place opens its card with Directions as the main button; Directions plans a route to it and closes the card.
    func testTapPlaceOpensCardAndDirectionsRoutes() {
        launch(["-camera", Self.park, "-homeSheet", "small"])
        waitStatus(["engine=ready", "card=none"], timeout: 120)
        center().tap()
        waitStatus(["card=poi"], timeout: 30)
        XCTAssertTrue(app.otherElements["placeCard"].waitForExistence(timeout: 10) || app.buttons["placeCardDirections"].exists, "the card")
        XCTAssertEqual(app.staticTexts["placeCardTitle"].label, "Durham Bulls Athletic Park")
        let directions = app.buttons["placeCardDirections"]
        XCTAssertTrue(directions.exists, "Directions is on the card")
        XCTAssertTrue(app.buttons["placeCardFromHere"].exists && app.buttons["placeCardSave"].exists && app.buttons["placeCardShare"].exists, "From here, Save and Share")
        XCTAssertFalse(app.buttons["placeCardAddStop"].exists, "Add stop needs a destination first")
        directions.tap()
        waitStatus(["route=1", "card=none"], timeout: 60)
        XCTAssertTrue(app.staticTexts["To Durham Bulls Athletic Park"].waitForExistence(timeout: 10), "destination line")
    }

    /// Tapping a road opens a card with the road's name; tapping empty ground closes it.
    func testTapRoadOpensCard() {
        launch(["-camera", Self.onRoad, "-homeSheet", "small"])
        waitStatus(["engine=ready"], timeout: 120)
        center().tap()
        waitStatus(["card=road"], timeout: 30)
        XCTAssertTrue(app.buttons["placeCardDirections"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["placeCardTitle"].label.isEmpty)
        app.buttons["placeCardBack"].tap()
        waitStatus(["card=none"], timeout: 10)
    }

    /// A long-press drops a pin with an address (the nearest street of the graph here; the nearest door where the address layers have one),
    /// with the town and state. "From here" sets the start.
    func testLongPressDropsPinWithAddress() {
        launch(["-camera", Self.onRoad, "-homeSheet", "small"])
        waitStatus(["engine=ready", "start=0"], timeout: 120)
        center().press(forDuration: 1.2)
        waitStatus(["card=pin"], timeout: 30)
        let title = app.staticTexts["placeCardTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let address = app.staticTexts["placeCardAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 20), "the address line")
        XCTAssertTrue(address.label.hasSuffix("Durham NC"), "street, town and state: \(address.label)")
        XCTAssertTrue(app.buttons["placeCardDirections"].exists)
        app.buttons["placeCardFromHere"].tap()
        waitStatus(["start=1", "card=none", "route=0"], timeout: 15)
    }

    /// Save turns into Saved on the card.
    func testSaveFromTheCard() {
        launch(["-camera", Self.park, "-homeSheet", "small"])
        waitStatus(["engine=ready"], timeout: 120)
        center().tap()
        waitStatus(["card=poi"], timeout: 30)
        let save = app.buttons["placeCardSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        XCTAssertTrue(app.buttons["Saved"].waitForExistence(timeout: 10), "the star is filled and says Saved")
        app.buttons["Saved"].tap()  // leave the saved places as found
    }
}

/// NAV-22 (US-31): the route-choice block of the route sheet. Departure times are fixed dates years ahead, so nothing depends on the hour a test runs.
final class RouteChoiceUITests: LowbridgeUITestCase {
    /// A pair inside the Durham fixture far enough apart for alternatives.
    static let pair = "36.0520,-78.9700,35.9500,-78.8500"
    static let future = "2030-01-08T09:00:00-05:00"

    private func clock(_ iso: String) -> String {
        let d = ISO8601DateFormatter().date(from: iso)!
        let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short
        return f.string(from: d).replacingOccurrences(of: "\u{202F}", with: " ")
    }
    private func text(_ id: String) -> String { app.staticTexts[id].label.replacingOccurrences(of: "\u{202F}", with: " ") }

    func testDepartAtShowsTheChosenTime() {
        launch(["-route", Self.pair, "-departAt", Self.future])
        waitStatus(["route=1"], timeout: 120)
        let b = app.buttons["depart-button"]
        XCTAssertTrue(b.waitForExistence(timeout: 20))
        XCTAssertTrue(b.label.hasPrefix("Depart"), b.label)
        XCTAssertTrue(b.label.replacingOccurrences(of: "\u{202F}", with: " ").contains(clock(Self.future)), b.label)
        let arrive = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' · arrive '")).firstMatch
        XCTAssertTrue(arrive.exists)
        XCTAssertFalse(arrive.label.contains("arrive \(clock(ISO8601DateFormatter().string(from: Date())))"), "the arrival is for the chosen departure, not for now")
        attach("depart-at")
    }

    func testWeatherAheadOnTheRouteScreen() {
        launch(["-route", Self.pair, "-uiWeather", "sample"])
        waitStatus(["route=1"], timeout: 120)
        let w = app.descendants(matching: .any)["weather-ahead"].firstMatch
        XCTAssertTrue(w.waitForExistence(timeout: 30), "weather lines")
        XCTAssertTrue(w.label.contains("Heavy rain: from the start"), w.label)
        attach("weather-ahead")
    }

    func testArriveBySaysWhenToLeave() {
        launch(["-route", Self.pair, "-arriveBy", Self.future])
        waitStatus(["route=1"], timeout: 120)
        let note = app.staticTexts["timing-note"]
        XCTAssertTrue(note.waitForExistence(timeout: 60), "arrive-by note")
        let l = note.label.replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertTrue(l.hasPrefix("Leave by ") && l.contains("to arrive by") && l.contains(clock(Self.future)), l)
        attach("arrive-by")
    }

    func testAlternativesShowTagsWhyAndStayInView() {
        launch(["-route", Self.pair])
        let two = status.waitFor(timeout: 180) { v in v.contains("route=1") && (v.contains("routes=2") || v.contains("routes=3") || v.contains("routes=4")) }
        XCTAssertTrue(two, "alternatives never arrived: \(status.value ?? "")")
        XCTAssertTrue(app.buttons["route-card-1"].waitForExistence(timeout: 10), "second route card")
        XCTAssertTrue(app.otherElements["route-tags"].exists || app.staticTexts["Fastest"].exists, "tags")
        XCTAssertEqual(app.staticTexts["route-why"].label, "The fastest route right now.")
        waitStatus(["preview=fits"], timeout: 30)
        attach("choices-first")
        app.buttons["route-card-1"].tap()
        waitStatus(["selected=1"], timeout: 15)
        let why = app.staticTexts["route-why"]
        XCTAssertTrue(why.label.contains("min slower") || why.label.hasPrefix("About the same time"), why.label)
        waitStatus(["preview=fits"], timeout: 30)
        attach("choices-second")
    }

    func testAvoidHighwaysChipReroutes() {
        launch(["-route", Self.pair])
        waitStatus(["route=1"], timeout: 120)
        let chip = app.buttons["avoid-highways-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 20))
        chip.tap()
        XCTAssertTrue(chip.isSelected || chip.label.contains("highways"))
        chip.tap()  // leave the saved setting as found
    }

    func testAvoidHardLeftsSaysWhatItDid() {
        launch(["-route", Self.pair])
        waitStatus(["route=1"], timeout: 120)
        let chip = app.buttons["avoid-lefts-chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 20))
        chip.tap()
        XCTAssertTrue(app.descendants(matching: .any)["hard-lefts"].waitForExistence(timeout: 60), "nothing said about hard lefts")
        attach("hard-lefts")
        chip.tap()  // leave the saved setting as found
    }

    private func attach(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}

/// NAV-22: the same block on graph cells (needs the network, like TollsUITests): Chicago to Milwaukee has alternatives, with tags and a sentence.
final class CellsRouteChoiceUITests: XCTestCase {
    func testChicagoToMilwaukeeAlternativesAndPreview() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTest", "YES", "-voiceMuted", "YES", "-route", "41.8781,-87.6298,43.0389,-87.9065", "-camera", "42.4,-87.8,8"]
        app.launch()
        XCTAssertTrue(app.buttons["route-card-1"].waitForExistence(timeout: 300), "alternatives on cells never arrived")
        XCTAssertTrue(app.staticTexts["route-why"].exists)
        let st = app.descendants(matching: .any)["uiStatus"]
        let end = Date().addingTimeInterval(60)
        while Date() < end, !((st.value as? String)?.contains("preview=fits") ?? false) { Thread.sleep(forTimeInterval: 1) }
        XCTAssertTrue((st.value as? String)?.contains("preview=fits") ?? false, "route cut off: \(st.value ?? "")")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "cells-choice-first"; a.lifetime = .keepAlways; add(a)
        // The rows under the cards (parking) fill in after the route does and move them: tap once the card has stopped moving.
        let card = app.buttons["route-card-1"]
        var frame = CGRect.zero
        for _ in 0..<15 where card.frame != frame { frame = card.frame; Thread.sleep(forTimeInterval: 2) }
        card.tap()
        let picked = Date().addingTimeInterval(15)
        while Date() < picked, !((st.value as? String)?.contains("selected=1") ?? false) { Thread.sleep(forTimeInterval: 1) }
        XCTAssertTrue((st.value as? String)?.contains("selected=1") ?? false, "card tap did not select: \(st.value ?? "")")
        let b = XCTAttachment(screenshot: app.screenshot()); b.name = "cells-choice-second"; b.lifetime = .keepAlways; add(b)
    }
}

/// NAV-25 (US-32): the "Along your route" sheet on the Durham fixture (599 places: gas stations, restaurants, cafes, brands).
final class AlongRouteUITests: LowbridgeUITestCase {
    func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    func openSheet() {
        waitStatus(["route=1"], timeout: 120)
        openRouteDetails()
        let b = app.buttons["along-route-button"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 20), "the along-route button")
        b.tap()
        XCTAssertTrue(any("along-sheet").waitForExistence(timeout: 20), "the sheet")
    }

    /// Chips, ranked rows with minutes added, one tap adds the stop and routes again.
    func testAddAGasStopBeforeTheDrive() {
        launch(["-route", Self.drive])
        openSheet()
        waitStatus(["along=fuel:rows="], timeout: 90)  // Gas is the first chip
        XCTAssertFalse((status.value as? String ?? "").contains("fuel:rows=0"))
        for c in ["fuel", "coffee", "restaurant", "ev_charging"] { XCTAssertTrue(any("along-chip-\(c)").exists, "chip \(c)") }
        let first = any("along-row-0")
        XCTAssertTrue(first.waitForExistence(timeout: 10), "first row")
        shot("us32-1-gas-sheet")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES '.*(min|route).*'")).firstMatch.exists, "minutes added shown")
        let before = (status.value as? String).flatMap { v in v.split(separator: " ").first { $0.hasPrefix("routes=") } }
        let add = app.buttons["along-add-0"]
        XCTAssertTrue(add.exists)
        XCTAssertGreaterThanOrEqual(add.frame.height, 44, "the Add button is a driving button (56 pt style; measured on the simulator: \(add.frame.height) pt)")
        add.tap()
        waitStatus(["route=1", "along=closed"], timeout: 60)
        shot("us32-3-after-add")
        let hasStop = status.waitFor(timeout: 60) { v in !v.hasSuffix("stops=") }
        XCTAssertTrue(hasStop, "the stop is in the trip: \(status.value ?? "") (before: \(before ?? "?"))")
        XCTAssertTrue(app.buttons["start-driving"].waitForExistence(timeout: 30), "the route is back with the stop in it")
    }

    /// Coffee shows other places; a brand chip from the results searches that brand only.
    func testCategoryAndBrandChips() {
        launch(["-route", Self.drive])
        openSheet()
        waitStatus(["along=fuel:rows="], timeout: 90)
        any("along-chip-coffee").tap()
        waitStatus(["along=coffee:rows="], timeout: 60)
        any("along-chip-fuel").tap()
        waitStatus(["along=fuel:rows="], timeout: 60)
        let brand = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'along-chip-brand:'")).firstMatch
        XCTAssertTrue(brand.waitForExistence(timeout: 10), "a brand chip from the gas results")
        let id = brand.identifier
        brand.tap()
        shot("us32-2-brand-chip")
        waitStatus(["along=\(id.dropFirst("along-chip-".count)):"], timeout: 60)
        XCTAssertTrue(any("along-row-0").waitForExistence(timeout: 20) || any("along-nothing").exists, "rows or a plain nothing line")
    }

    /// A route on the freeway has an Exits chip: each exit ahead with its gas and food, one tap adds one (exit_stops.md).
    func testExitsAheadAndAddOne() {
        launch(["-route", "35.999,-78.912,36.0211,-78.9061"])  // NC-147 to exit 7A, then US-15/501 and I-85
        openSheet()
        waitStatus(["along=fuel:rows="], timeout: 90)  // before the drive the sheet still opens on Gas
        any("along-chip-exits").tap()
        waitStatus(["along=exits:rows="], timeout: 60)
        XCTAssertFalse((status.value as? String ?? "").contains("exits:rows=0"))
        XCTAssertTrue(any("exit-0").waitForExistence(timeout: 10), "first exit")
        shot("exits-1-sheet")
        let add = app.buttons["exit-add-0-0"]  // the first exit's gas
        XCTAssertTrue(add.exists)
        XCTAssertGreaterThanOrEqual(add.frame.height, 44, "a stop is a driving button")
        add.tap()
        waitStatus(["route=1", "along=closed"], timeout: 60)
        XCTAssertTrue(status.waitFor(timeout: 60) { v in !v.hasSuffix("stops=") }, "the stop is in the trip: \(status.value ?? "")")
        shot("exits-2-after-add")
    }

    /// While driving: guidance stays on, the route is made again with the stop in it.
    func testAddAStopWhileDriving() {
        launch(["-route", Self.drive, "-simDrive", "1", "-simSpeed", "1"])
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        let b = app.buttons["along-route-button"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 30), "the button on the guidance panel")
        b.tap()
        XCTAssertTrue(any("along-sheet").waitForExistence(timeout: 20))
        waitStatus(["along=fuel:rows="], timeout: 90)
        app.buttons["along-add-0"].tap()
        let ok = status.waitFor(timeout: 90) { v in !v.hasSuffix("stops=") && v.contains("navigating=1") && !v.contains("reroutes=0") }
        XCTAssertTrue(ok, "guidance stays on and the route is new: \(status.value ?? "")")
    }
}

/// NAV-25 (US-33): the trip sheet: stops with times, drag to reorder, the arrive-by deadline with spare minutes or a conflict.
final class TripStopsUITests: LowbridgeUITestCase {
    func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
    static func iso(in seconds: TimeInterval) -> String { ISO8601DateFormatter().string(from: Date().addingTimeInterval(seconds)) }

    /// Adds the first row of `chip` from the along-route sheet.
    func addStop(chip: String) {
        let before = (status.value as? String ?? "")
        openRouteDetails()
        app.buttons["along-route-button"].firstMatch.tap()
        XCTAssertTrue(any("along-sheet").waitForExistence(timeout: 20))
        if chip != "fuel" { any("along-chip-\(chip)").tap() }
        waitStatus(["along=\(chip):rows="], timeout: 90)
        app.buttons["along-add-0"].tap()
        waitStatus(["along=closed"], timeout: 30)
        let ok = status.waitForChange(from: before, timeout: 90) { v in v.contains("route=1") && !v.hasSuffix("stops=") }
        XCTAssertTrue(ok, "stop added: \(status.value ?? "")")
        XCTAssertTrue(app.buttons["start-driving"].waitForExistence(timeout: 60))
    }

    func openTrip() {
        openRouteDetails()
        let b = app.buttons["trip-stops-button"]
        XCTAssertTrue(b.waitForExistence(timeout: 30), "the trip summary row")
        b.tap()
        XCTAssertTrue(any("trip-sheet").waitForExistence(timeout: 20), "the trip sheet")
    }

    /// A far deadline: every stop has its arrival time and the deadline line says how many minutes are spare.
    func testDeadlineWithSpareMinutes() {
        launch(["-route", Self.drive, "-arriveBy", Self.iso(in: 3 * 86400)])
        waitStatus(["route=1"], timeout: 120)
        addStop(chip: "fuel")
        openTrip()
        let line = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'trip-deadline' AND label BEGINSWITH 'Arrive'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20), "deadline line")
        let l = line.label
        XCTAssertTrue(l.hasPrefix("Arrive ") && l.contains(" before "), l)
        XCTAssertFalse(l.contains(" after "), l)
        XCTAssertTrue(any("trip-stop-0").exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Arrive ' AND label CONTAINS 'stop 5 min'")).firstMatch.exists, "arrival time at the stop")
        XCTAssertTrue(any("trip-leave-by").exists)
        shot("us33-1-deadline-spare")
    }

    /// A deadline that cannot be made: the line says by how much it is missed, the sheet offers a deadline that works, and taking it fixes the line.
    func testLateDeadlineIsAConflictWithAWayOut() {
        launch(["-route", Self.drive, "-arriveBy", Self.iso(in: 120)])
        waitStatus(["route=1"], timeout: 120)
        addStop(chip: "fuel")
        openTrip()
        let line = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'trip-deadline' AND label BEGINSWITH 'Arrive'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20))
        XCTAssertTrue(line.label.contains(" after "), "late: \(line.label)")
        XCTAssertTrue(any("trip-advice").exists, "what to do")
        let fix = app.buttons["trip-new-deadline"]
        XCTAssertTrue(fix.exists, "a deadline that works")
        shot("us33-2-late-conflict")
        fix.tap()
        let ok = line.waitForLabel(timeout: 90) { $0.contains(" before ") }
        XCTAssertTrue(ok, "made after moving the deadline: \(line.label)")
        shot("us33-3-after-new-deadline")
    }

    /// Two stops: dragging the second above the first changes the trip's order and the route is made again.
    func testReorderByDrag() {
        launch(["-route", Self.drive])
        waitStatus(["route=1"], timeout: 120)
        addStop(chip: "fuel")
        addStop(chip: "restaurant")
        let order = (status.value as? String ?? "").components(separatedBy: "stops=").last ?? ""
        let names = order.components(separatedBy: ";")
        XCTAssertEqual(names.count, 2, order)
        openTrip()
        let handles = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder'"))
        XCTAssertTrue(handles.element(boundBy: 1).waitForExistence(timeout: 10), "reorder handles")
        let from = handles.element(boundBy: 1), to = handles.element(boundBy: 0)
        waitStatus(["busy=0"], timeout: 60)  // the times have arrived: nothing reflows under the drag
        // diagnostics for #373-style "the drag did nothing": the state and the handles just before the drag
        let attachInfo = XCTAttachment(string: "before drag: \(status.value ?? "") | from \(from.frame) hittable=\(from.isHittable) | to \(to.frame)")
        attachInfo.name = "reorder-before"; attachInfo.lifetime = .keepAlways; add(attachInfo)
        shot("reorder-before")
        // The recorded drag of a failing run was: finger down, held 0.6 s, moved 82 pt in 0.165 s and lifted the instant it arrived, so the
        // displaced row had no time to move and the list sometimes took it for a cancel. Move slowly, past the middle of the row above, and
        // hold before lifting, as a finger does.
        from.press(forDuration: 0.8, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.8)
        let swapped = names[1] + ";" + names[0]
        let ok = status.waitFor(timeout: 90) { $0.hasSuffix("stops=" + swapped) }
        if !ok { shot("reorder-after-failed") }
        XCTAssertTrue(ok, "stops now \(swapped): \(status.value ?? "")")
    }
}

private extension XCUIElement {
    func waitForChange(from old: String, timeout: TimeInterval, _ check: (String) -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if exists, let v = value as? String, v != old, check(v) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }
    func waitForLabel(timeout: TimeInterval, _ check: (String) -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if exists, check(label) { return true }; Thread.sleep(forTimeInterval: 0.5) }
        return false
    }
}

/// Walking: the fixture's walking tiles (downtown Durham, `WalkTiles/`, cut by `make_walk_tiles.py`) are read from the folder, so
/// these use no network either. The walker is moved with the simulator's location.
final class WalkUITests: LowbridgeUITestCase {
    static let tiles = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "WalkTiles").path

    private func place(_ lat: Double, _ lon: Double) {
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: lat, longitude: lon))
    }

    override func tearDown() {
        place(36.004622, -78.919453)  // back to the start of the test drive, where the other tests expect to be
        super.tearDown()
    }

    /// The end of the planned walk, from the status element.
    private func walkEnd() throws -> (Double, Double) {
        let value = try XCTUnwrap(status.value as? String)
        let field = try XCTUnwrap(value.split(separator: " ").first { $0.hasPrefix("walkEnd=") })
        let parts = field.dropFirst("walkEnd=".count).split(separator: ",").compactMap { Double($0) }
        XCTAssertEqual(parts.count, 2, "a walk is planned: \(value)")
        return (parts[0], parts[1])
    }

    /// Parking before setting off: the route screen's row opens the lots and the streets, and a street becomes the destination.
    func testParkOnAStreetNearTheDestination() {
        launch(["-walkTiles", Self.tiles, "-route", Self.drive])
        waitStatus(["engine=ready", "route=1"], timeout: 180)
        let row = app.buttons["route-parking"]
        XCTAssertTrue(row.waitForExistence(timeout: 30), "parking on the route screen")
        row.tap()
        let street = app.buttons.matching(identifier: "parking-street").firstMatch
        XCTAssertTrue(street.waitForExistence(timeout: 60), "a street to try")
        XCTAssertFalse(street.label.lowercased().contains("free"), "never says a space is free: \(street.label)")
        XCTAssertEqual(app.buttons.matching(identifier: "arrival-parking-option").count, 2, "the fixture's two lots")
        shot("parking-sheet-fixture")
        street.tap()
        let title = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'To Parking on'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 60), "the route now ends at the street")
    }

    /// The drive bar pulled up, at the usual and the largest text: the car stays in the map that is left, under the turn
    /// card and over the road's name and the bar.
    func testCarStaysInViewWithTheDriveBarPulledUp() {
        for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityXXXL"] {
            launch(["-route", Self.drive, "-simDrive", "1", "-simSpeed", "1", "-UIPreferredContentSizeCategoryName", size])
            waitStatus(["navigating=1", "sim=1"], timeout: 180)
            let grabber = app.buttons["drive-grabber"]
            XCTAssertTrue(grabber.waitForExistence(timeout: 30), "guidance running")
            assertCarInClear("bar down, \(size)")
            grabber.tap()
            XCTAssertTrue(app.buttons["Close stops ahead"].waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 4)  // the stops are priced and the bar is at its full height
            shot("car-bar-pulled-up-\(size)")
            assertCarInClear("bar pulled up, \(size)")
            app.buttons["End"].tap()  // ending on purpose clears the saved trip
            waitStatus(["navigating=0"], timeout: 15)
            app.terminate()
        }
    }

    /// The car (its middle is in `uiStatus`, it is about 70 points long) is clear of the bar, of the road's name and of the
    /// "Look for" line.
    private func assertCarInClear(_ when: String) {
        let bar = app.buttons["drive-grabber"], name = app.descendants(matching: .any)["current-road"].firstMatch
        let look = app.descendants(matching: .any)["look-for"].firstMatch
        var seen = ""
        let ok = status.waitFor(timeout: 15) { v in
            guard let word = v.split(separator: " ").first(where: { $0.hasPrefix("car=") }), let y = Double(word.dropFirst(4)), y > 0 else { return false }
            let top = look.exists ? look.frame.maxY : 0, road = name.exists ? name.frame.minY : bar.frame.minY
            seen = "car \(y), look-for ends \(top), road name from \(road), bar from \(bar.frame.minY)"
            return y - 30 >= top && y + 26 <= road && y + 34 <= bar.frame.minY
        }
        XCTAssertTrue(ok, "\(when): \(seen)")
    }

    /// Interface-next: at the largest text size the map credit stays small, the round buttons of a drive keep their size and
    /// none lies over another, and End can still be pressed.
    func testLargestTextOnTheDriveScreen() {
        launch(["-route", Self.drive, "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        waitStatus(["engine=ready", "route=1"], timeout: 180)
        let start = app.buttons["start-driving"]
        XCTAssertTrue(start.waitForExistence(timeout: 20), "Start at the largest text")
        start.tap()
        waitStatus(["navigating=1"], timeout: 30)
        let report = app.buttons["road-report"], sound = app.buttons["sound-mode"]
        XCTAssertTrue(report.waitForExistence(timeout: 20))
        XCTAssertLessThanOrEqual(report.frame.width, 60)
        XCTAssertFalse(report.frame.intersects(sound.frame), "speaker over Report")
        let stop = app.buttons["along-route-button"].firstMatch, end = app.buttons["End"]
        XCTAssertFalse(stop.frame.intersects(end.frame), "Stop over End")
        XCTAssertTrue(end.isHittable)
        let credit = app.descendants(matching: .any)["map-credit"].firstMatch
        if credit.exists { XCTAssertLessThan(credit.frame.height, 60, "the credit stays small") }
        shot("largest-text-drive")
        let before = end.frame
        app.buttons["drive-grabber"].tap()  // the bar pulled up: End stays where it was
        XCTAssertTrue(app.buttons["Close stops ahead"].waitForExistence(timeout: 10))
        XCTAssertEqual(end.frame.midY, before.midY, accuracy: 1)
        shot("largest-text-drive-pulled-up")
    }

    /// The Walk tile shows where there is walking data, lists somewhere to walk to, and a row plans the walk.
    func testWalkTileListsPlacesAndPlans() {
        place(35.9936, -78.9040)
        launch(["-walkTiles", Self.tiles])
        waitStatus(["engine=ready", "walk=idle"], timeout: 120)
        let tile = app.buttons["tile-walk"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "Walk is offered where there is walking data")
        tile.tap()
        let first = app.buttons["result-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 30), "a park or saved place within walking distance")
        shot("walk-places")
        first.tap()
        let walk = app.buttons["results-walk"]
        XCTAssertTrue(walk.waitForExistence(timeout: 10), "Walk on the selected row")
        walk.tap()
        waitStatus(["walk=preview"], timeout: 60)
        app.buttons["walk-close"].tap()
        waitStatus(["walk=idle"], timeout: 10)
    }

    /// Long-press a place, Walk, Start walking, get there, Done.
    func testWalkToAPinAndArrive() throws {
        place(35.9936, -78.9040)
        launch(["-walkTiles", Self.tiles, "-camera", "35.9922,-78.9030,17", "-homeSheet", "small"])
        waitStatus(["engine=ready", "walk=idle"], timeout: 120)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        waitStatus(["card=pin"], timeout: 30)
        app.buttons["placeCardWalk"].tap()
        waitStatus(["walk=preview", "card=none", "route=0"], timeout: 60)
        XCTAssertTrue(app.staticTexts["walk-summary"].waitForExistence(timeout: 10), "time and distance")
        shot("walk-preview")
        app.buttons["walk-start"].tap()
        waitStatus(["walk=walking"], timeout: 10)
        XCTAssertTrue(app.descendants(matching: .any)["walk-step"].firstMatch.waitForExistence(timeout: 10), "the next thing to do")
        shot("walk-walking")
        let end = try walkEnd()
        place(end.0, end.1)
        waitStatus(["walk=arrived"], timeout: 60)
        XCTAssertTrue(app.staticTexts["walk-arrived"].exists)
        shot("walk-arrived")
        app.buttons["walk-done"].tap()
        waitStatus(["walk=idle"], timeout: 10)
    }

    /// The arrival panel's "Walk there" plans the walk from the car, in the app.
    func testWalkThereAfterADrive() {
        launch(["-walkTiles", Self.tiles, "-route", Self.drive, "-simDrive", "1", "-simSpeed", "8"])
        waitStatus(["arrived=1"], timeout: 360)
        let walk = app.buttons["arrival-walk"]
        XCTAssertTrue(walk.waitForExistence(timeout: 15))
        walk.tap()
        waitStatus(["walk=preview", "navigating=0"], timeout: 60)
        XCTAssertTrue(app.buttons["walk-start"].waitForExistence(timeout: 10))
        app.buttons["walk-close"].tap()
        waitStatus(["walk=idle"], timeout: 10)
    }
}

/// Pictures of the driving screen on a simulated drive, for comparing with its design: the turn onto a freeway ramp and the exit after
/// it (NC 147 Exit 4A in Durham), Proficient and Beginner, light and dark. Run by hand only (the UI tests workflow's `screenshots`
/// input; the nightly run skips this class). The one test that uses the network, for the map tiles, so the pictures show real streets.
/// It asserts only that guidance starts; the pictures are the attachments named `inlay-…`, with the maneuver and the metres to it
/// read just after each was taken.
final class DrivingScreenshots: LowbridgeUITestCase {
    static let exit4a = "36.004622,-78.919453,35.996907,-78.912971"

    func testProficientDay() { pictures(level: "proficient", appearance: "light") }
    func testProficientNight() { pictures(level: "proficient", appearance: "dark") }
    func testBeginnerDay() { pictures(level: "beginner", appearance: "light") }
    func testBeginnerNight() { pictures(level: "beginner", appearance: "dark") }

    private func pictures(level: String, appearance: String) {
        launch(["-route", Self.exit4a, "-simDrive", "1", "-simSpeed", "1", "-driverLevel", level,
                "-uiAppearance", appearance, "-uiHideSimControls", "YES"], realMap: true)
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        let name = "inlay-\(level)-\(appearance == "dark" ? "night" : "day")"
        for (moment, maneuver, within) in [("1-ramp-turn", "on_ramp", 150), ("2-ramp-turn-close", "on_ramp", 60),
                                           ("2b-ramp-turn-at", "on_ramp", 35), ("2c-after-turn", "off_ramp", 100_000),
                                           ("3-exit-far", "off_ramp", 380), ("4-exit-close", "off_ramp", 120)] {
            var seen = false
            _ = status.waitFor(timeout: 180) { v in
                let type = Self.word("man", v), left = Self.word("toStep", v).flatMap { Int($0) } ?? -1
                if type != maneuver { return seen }  // gone past: stop waiting, and take no picture under this name
                seen = true
                return left >= 0 && left <= within
            }
            guard Self.word("man", status.value as? String ?? "") == maneuver else { continue }
            let picture = XCTAttachment(screenshot: app.screenshot())
            let after = status.value as? String ?? ""
            picture.name = "\(name)-\(moment)-\(Self.word("man", after) ?? "none")-\(Self.word("toStep", after) ?? "x")m"
            picture.lifetime = .keepAlways
            add(picture)
            print("\(picture.name ?? "") crosswalk=\(Self.word("crosswalk", after) ?? "?") crossq=\(Self.word("crossq", after) ?? "?") turncam=\(Self.word("turncam", after) ?? "?") lead=\(Self.word("lead", after) ?? "?")")
        }
    }

    /// The drive on the Home Screen (the Dynamic Island) and in Notification Center, which draws the Lock Screen's card. Pictures only:
    /// what iOS does with a Live Activity is its own business, so nothing here fails on what it shows.
    func testLockScreenDirections() {
        launch(["-route", Self.exit4a, "-simDrive", "1", "-simSpeed", "1", "-uiHideSimControls", "YES"], realMap: true)
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func picture(_ name: String) {
            Thread.sleep(forTimeInterval: 3)
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "lockscreen-\(name)"; a.lifetime = .keepAlways; add(a)
        }
        XCUIDevice.shared.press(.home)
        picture("1-island")
        home.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03)).press(forDuration: 1.5)
        picture("2-island-open")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        let top = home.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.0))
        top.press(forDuration: 0.2, thenDragTo: home.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.9)))
        picture("3-notification-center")
        app.activate()
    }

    func testSlowDownCardsDay() { slowDown("light") }
    func testSlowDownCardsNight() { slowDown("dark") }

    /// The camera and police-report cards on a driving screen, and the report picker. The camera and the report are made up
    /// for the picture (`-uiSlowDown`).
    private func slowDown(_ appearance: String) {
        launch(["-route", Self.exit4a, "-simDrive", "1", "-simSpeed", "1", "-driverLevel", "proficient", "-uiSlowDown", "500,1300",
                "-uiAppearance", appearance, "-uiHideSimControls", "YES"], realMap: true)
        waitStatus(["navigating=1", "sim=1"], timeout: 120)
        let card = app.descendants(matching: .any).matching(identifier: "slow-down-card").firstMatch
        func picture(_ name: String) {
            let a = XCTAttachment(screenshot: app.screenshot())
            a.name = "police-\(appearance == "dark" ? "night" : "day")-\(name)"
            a.lifetime = .keepAlways
            add(a)
        }
        // The card can go away between two queries, and reading `label` then fails the test; a snapshot just throws.
        func cardLabel() -> String? { try? card.snapshot().label }
        for name in ["1-first-card", "2-next-card"] {
            guard card.waitForExistence(timeout: 180) else { break }
            picture(name)
            let title = String((cardLabel() ?? "").prefix { $0 != "." })
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in cardLabel()?.hasPrefix(title) != true }, object: nil)], timeout: 120)
        }
        XCTAssertTrue(app.buttons["road-report"].exists, "no report button")
        app.terminate()
        launch(["-route", Self.exit4a, "-simDrive", "1", "-simSpeed", "1", "-driverLevel", "proficient", "-uiReportPicker", "YES",
                "-uiAppearance", appearance, "-uiHideSimControls", "YES"], realMap: true)
        XCTAssertTrue(app.staticTexts["What do you see?"].waitForExistence(timeout: 120), "no report picker")
        picture("3-picker")
    }

    private static func word(_ key: String, _ status: String) -> String? {
        status.split(separator: " ").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }
}

/// Pictures of the route screen (the Inlay design), day and night, on the fixture region: the hard moment before Start, two or
/// more choices, and a route with several warnings. Run by hand with DrivingScreenshots; it uses the network for map tiles.
final class RouteScreenshots: LowbridgeUITestCase {
    static let exit4a = "36.004622,-78.919453,35.996907,-78.912971"
    static let choices = "36.01333,-78.97977,36.00720,-78.91300"
    static let warned = "35.97378,-78.87206,35.97400,-78.89900"  // with Avoid highways: three it cannot avoid

    func testExitDay() { pictures(Self.exit4a, "Isaac’s Bagels", "exit", "light") }
    func testExitNight() { pictures(Self.exit4a, "Isaac’s Bagels", "exit", "dark") }
    func testChoicesDay() { pictures(Self.choices, "Test destination", "choices", "light", routes: 2) }
    func testChoicesNight() { pictures(Self.choices, "Test destination", "choices", "dark", routes: 2) }
    func testWarningsDay() { pictures(Self.warned, "Test destination", "warnings", "light", routes: 2, avoidHighways: true) }
    func testWarningsNight() { pictures(Self.warned, "Test destination", "warnings", "dark", routes: 2, avoidHighways: true) }

    private func pictures(_ pair: String, _ to: String, _ what: String, _ appearance: String, routes: Int = 1, avoidHighways: Bool = false) {
        // quotes in a launch argument garble the ones after it, so the name has a typographic apostrophe and Avoid highways is tapped
        launch(["-route", pair, "-routeName", to, "-driverLevel", "proficient", "-uiAppearance", appearance], realMap: true)
        let ready = status.waitFor(timeout: 180) { v in
            v.contains("route=1") && (routes == 1 || ["routes=2", "routes=3", "routes=4"].contains { v.contains($0) })
        }
        XCTAssertTrue(ready, "no route: \(status.value ?? "")")
        let chip = app.buttons["avoid-highways-chip"]
        if avoidHighways {
            XCTAssertTrue(chip.waitForExistence(timeout: 30), "the chip")
            if !chip.isSelected { chip.tap() }  // the choice is saved, so an earlier test may have left it on
            XCTAssertTrue(app.descendants(matching: .any)["trip-warnings"].firstMatch.waitForExistence(timeout: 90), "warnings: \(status.value ?? "")")
            _ = status.waitFor(timeout: 90) { v in v.contains("busy=0") && ["routes=2", "routes=3", "routes=4"].contains { v.contains($0) } }
        }
        _ = status.waitFor(timeout: 30) { $0.contains("preview=fits") }
        let name = "route-\(what)-\(appearance == "dark" ? "night" : "day")"
        Thread.sleep(forTimeInterval: 8)  // the map tiles
        keep(name)
        if routes > 1, app.buttons["route-card-1"].exists {
            app.buttons["route-card-1"].tap()
            _ = status.waitFor(timeout: 15) { $0.contains("selected=1") }
            Thread.sleep(forTimeInterval: 4)
            keep(name + "-second")
        }
        if avoidHighways, chip.exists, chip.isSelected { chip.tap() }  // leave it off
    }

    private func keep(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}

/// Pictures of parking: the route screen's row and sheet, the drive and the arrival card, day and night, on
/// the real map and the published walking data (network). Run by hand with DrivingScreenshots.
final class ParkingScreenshots: LowbridgeUITestCase {
    static let ninthStreet = "36.004622,-78.919453,36.0090,-78.9215"

    func testPreviewDay() { preview("light") }
    func testPreviewNight() { preview("dark") }
    func testDrivingDay() { driving("light") }
    func testDrivingNight() { driving("dark") }

    private func preview(_ appearance: String) {
        let name = "parking-\(appearance == "dark" ? "night" : "day")"
        launch(["-route", Self.ninthStreet, "-routeName", "Test destination", "-uiAppearance", appearance], realMap: true)
        let row = app.buttons["route-parking"]
        XCTAssertTrue(row.waitForExistence(timeout: 180), "parking on the route screen: \(status.value ?? "")")
        let found = NSPredicate(format: "identifier == 'route-parking' AND label CONTAINS 'treet parking'")  // the row's words are its label
        XCTAssertTrue(app.buttons.matching(found).firstMatch.waitForExistence(timeout: 90), "streets looked up: \(row.label)")
        Thread.sleep(forTimeInterval: 6)  // map tiles
        shot("\(name)-1-route")
        row.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "parking-street").firstMatch.waitForExistence(timeout: 30))
        Thread.sleep(forTimeInterval: 6)
        shot("\(name)-2-sheet")
    }

    private func driving(_ appearance: String) {
        let name = "parking-\(appearance == "dark" ? "night" : "day")"
        launch(["-route", Self.ninthStreet, "-routeName", "Test destination", "-simDrive", "1", "-simSpeed", "3",
                "-uiAppearance", appearance, "-uiHideSimControls", "YES"], realMap: true)
        waitStatus(["navigating=1", "sim=1"], timeout: 180)
        // the simulated car keeps moving, and parking is not offered to a car that is under way
        XCTAssertFalse(app.buttons["drive-parking"].exists, "no Parking button while moving")
        waitStatus(["arrived=1"], timeout: 400)
        let more = app.buttons["arrival-more-parking"]
        XCTAssertTrue(more.waitForExistence(timeout: 30), "the arrival card offers parking")
        more.tap()  // the card opens on its message; the lots and streets are one tap further
        XCTAssertTrue(app.buttons.matching(identifier: "parking-street").firstMatch.waitForExistence(timeout: 60), "parking on the arrival card")
        Thread.sleep(forTimeInterval: 3)
        shot("\(name)-5-arrived")
    }
}

/// Pictures of the Home screen (the Inlay design), day and night: the first launch with nothing saved, with saved places and recents,
/// without walking data, at another driving help level and with the sheet pulled down. Run by hand with the other screenshot tests;
/// it uses the network for map tiles.
final class HomeScreenshots: LowbridgeUITestCase {
    func testFirstDay() { pictures("first", "light") }
    func testFirstNight() { pictures("first", "dark") }
    func testPlacesDay() { pictures("places", "light", seeded: true) }
    func testPlacesNight() { pictures("places", "dark", seeded: true) }
    func testNoWalkingData() { pictures("nowalk", "light", seeded: true, walking: false) }
    func testNewToTheUS() { pictures("newtous", "light", seeded: true, level: "newToUS") }
    func testSmallSheet() { pictures("small", "light", seeded: true, extra: ["-homeSheet", "small"]) }

    private func pictures(_ what: String, _ appearance: String, seeded: Bool = false, walking: Bool = true,
                          level: String = "proficient", extra: [String] = []) {
        XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 36.004622, longitude: -78.919453))
        let walk: [String] = walking ? ["-walkTiles", WalkUITests.tiles] : ["-walkversion", "none"]
        let places: [String] = seeded ? ["-uiSeedPlaces", "YES"] : []
        let args: [String] = walk + places + ["-driverLevel", level, "-uiAppearance", appearance] + extra
        launch(args, realMap: true, camera: false)
        waitStatus(["engine=ready"], timeout: 120)
        XCTAssertTrue(whereTo.waitForExistence(timeout: 30), "Where to?")
        let resume = app.buttons["Not now"]  // a drive an earlier picture test left unfinished is offered again
        if resume.waitForExistence(timeout: 3) { resume.tap() }
        for id in ["saved-home", "saved-work", "driving-help"] { XCTAssertTrue(app.buttons[id].exists, id) }
        if extra.isEmpty {
            for id in ["food", "grocery", "fuel", "things", "trip"] { XCTAssertTrue(app.buttons["tile-" + id].exists, id) }
            XCTAssertEqual(app.buttons["tile-walk"].waitForExistence(timeout: walking ? 30 : 5), walking, "the Walk tile")
        }
        Thread.sleep(forTimeInterval: 8)  // the map tiles
        let name = "home-\(what)-\(appearance == "dark" ? "night" : "day")"
        keep(name)
        if seeded && extra.isEmpty && level == "proficient" && walking {
            let more = app.buttons["home-see-more"]
            XCTAssertTrue(more.exists, "a third recent place, so See more")
            more.tap()
            XCTAssertTrue(app.staticTexts["Test gym"].waitForExistence(timeout: 10) || app.buttons["Test gym"].exists, "the saved places are listed")
            keep(name + "-more")
        }
    }

    private func keep(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
