import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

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

    // MARK: ND-2: the lines

    func warning(_ k: RoadWarning.Kind, at: Double, detail: String = "") -> RoadWarning {
        var w = RoadWarning(kind: k, at_m: at, location: GeoPoint(latitude: 35.9 + at * 1e-5, longitude: -79.0)); w.detail = detail; return w
    }

    func testLookForCardNeverSaysItIsSafeAndCoversEachTurn() {
        for type in ["turn", "merge", "off_ramp", "on_ramp", "keep", "u_turn", "continue", "roundabout", "fork", "depart"] {
            for mod in ["left", "right", "slight_right", "sharp_left", "uturn", nil] as [String?] {
                for flags in 0..<16 {
                    guard let l = Coaching.lookFor(type: type, modifier: mod, signal: flags & 1 != 0, stop: flags & 2 != 0, giveWay: flags & 4 != 0,
                                                   inNYC: flags & 8 != 0)?.lowercased() else { continue }
                    XCTAssertFalse(l.contains("safe") || l.contains("clear to") || l.contains("you can go"), l)
                }
            }
        }
        let right = Coaching.lookFor(type: "turn", modifier: "right", signal: true, stop: false, giveWay: false, inNYC: false)!
        XCTAssertTrue(right.contains("No Turn on Red") && right.contains("people crossing"))
        XCTAssertTrue(Coaching.lookFor(type: "turn", modifier: "right", signal: true, stop: false, giveWay: false, inNYC: true)!.hasPrefix("No right on red"))
    }

    func testEveryLineIsShortAndNeverSaysItIsSafe() {
        var lines: [String] = []
        for exit in [nil, 1, 2, 3, 9] as [Int?] { lines.append(Coaching.maneuverLine(type: "roundabout", modifier: nil, roundaboutExit: exit, signal: false, inNYC: false)!) }
        for mod in ["left", "right", "slight_right", nil] as [String?] { if let l = Coaching.maneuverLine(type: "off_ramp", modifier: mod, roundaboutExit: nil, signal: false, inNYC: false) { lines.append(l) } }
        for nyc in [false, true] { lines.append(Coaching.maneuverLine(type: "turn", modifier: "right", roundaboutExit: nil, signal: true, inNYC: nyc)!) }
        lines.append(Coaching.maneuverLine(type: "turn", modifier: "left", roundaboutExit: nil, signal: true, inNYC: false)!)
        lines.append(Coaching.maneuverLine(type: "merge", modifier: nil, roundaboutExit: nil, signal: false, inNYC: false)!)
        for k in RoadWarning.Kind.allCases { if let l = Coaching.warningLine(warning(k, at: 0)) { lines.append(l) } }
        lines.append(Coaching.warningLine(warning(.stop, at: 0, detail: "all"))!)
        XCTAssertGreaterThanOrEqual(lines.count, 18)
        for l in lines {
            XCTAssertLessThanOrEqual(l.split(whereSeparator: { $0 == " " }).count, Coaching.maxWords, l)
            let words = Set(l.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
            for bad in ["safe", "safely", "clear", "okay", "ok", "fine"] { XCTAssertFalse(words.contains(bad), l) }
            XCTAssertFalse(l.lowercased().contains("go ahead"), l)
        }
    }

    func testScriptWording() {
        func m(_ t: String, _ mod: String?, exit: Int? = nil, signal: Bool = false, nyc: Bool = false) -> String? {
            Coaching.maneuverLine(type: t, modifier: mod, roundaboutExit: exit, signal: signal, inNYC: nyc)
        }
        XCTAssertEqual(m("turn", "right", signal: true), "If red, stop. Look for No Turn sign.")
        XCTAssertEqual(m("turn", "right", signal: true, nyc: true), "New York City: no right on red.")
        XCTAssertNil(m("turn", "right"))  // no signal on the map: no right-on-red coaching
        XCTAssertEqual(m("turn", "left"), "Left turn. Yield to oncoming cars.")
        XCTAssertNil(m("turn", "slight_right", signal: true)); XCTAssertNil(m("turn", "straight")); XCTAssertNil(m("arrive", nil))
        XCTAssertEqual(m("roundabout", nil, exit: 2), "Roundabout. Yield, take the second exit.")
        XCTAssertEqual(m("merge", nil), "Merging. Match traffic speed. Signal.")
        XCTAssertEqual(m("off_ramp", "slight_right"), "Exit right. Signal now.")
        XCTAssertEqual(m("off_ramp", "slight_left"), "Exit left. Signal now.")
        XCTAssertEqual(m("turn", "sharp_right", signal: true), m("turn", "right", signal: true))
        XCTAssertEqual(m("turn", "sharp_left"), m("turn", "left"))
        XCTAssertEqual(Coaching.warningLine(warning(.stop, at: 0, detail: "all")), "All-way stop. Stop fully. Check traffic and people.")
        XCTAssertEqual(Coaching.warningLine(warning(.stop, at: 0)), "Stop sign ahead. Stop fully.")
        XCTAssertEqual(Coaching.warningLine(warning(.giveWay, at: 0)), "Yield ahead. Slow down.")
        XCTAssertEqual(Coaching.warningLine(warning(.schoolZone, at: 0)), "School zone. Slow down.")
        XCTAssertEqual(Coaching.warningLine(warning(.railCrossing, at: 0)), "Railroad crossing. Look both ways.")
        XCTAssertEqual(Coaching.warningLine(warning(.calming, at: 0)), "Speed bump ahead. Slow down.")
        XCTAssertNil(Coaching.warningLine(warning(.speedCamera, at: 0)))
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

    /// The routes the engine wrote (not names typed in a test): every exit on them has a spoken line, a card and a summary entry.
    func testExitsOnRecordedRoutesAreCoached() throws {
        var exits = 0
        for name in ["chapelhill-greensboro", "durham-raleigh", "lb091-nc147-exit3", "lb091-nc147-exit4a"] {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).route.json")
            let ms = try JSONDecoder().decode(Route.self, from: Data(contentsOf: file)).maneuvers
            let here = ms.filter { $0.type == "off_ramp" }
            exits += here.count
            for m in here {
                let line = Coaching.maneuverLine(type: m.type, modifier: m.modifier, roundaboutExit: nil, signal: false, inNYC: false)
                XCTAssertTrue(line?.hasPrefix("Exit ") ?? false, "\(name): \(m.instruction)")
                XCTAssertNotNil(Coaching.lookFor(type: m.type, modifier: m.modifier, signal: false, stop: false, giveWay: false, inNYC: false), m.instruction)
            }
            let steps = ms.map { CoachSummary.Step(type: $0.type, modifier: $0.modifier, at_m: 0, inNYC: false) }
            XCTAssertEqual(CoachSummary.items(steps: steps, warnings: []).first { $0.topic == .exit }?.count ?? 0, here.count, name)
        }
        XCTAssertGreaterThan(exits, 3)
    }

    // MARK: ND-2: when

    /// A freeway at 29 m/s toward an exit 5 km along: "Signal now" waits until the exit is near, and clears the exit's last prompt.
    func testExitCueIsSaidNearTheExitNotMilesBefore() {
        for level in [DriverLevel.newToUS, .beginner] {
            var c = NewDriverCoach(); c.level = level
            var prompter = VoicePrompter()
            let step = NewDriverCoach.Step(route: 1, step: 1, type: "off_ramp", modifier: "slight_right", roundaboutExit: nil, at_m: 5000, inNYC: false)
            var cues: [(time: Double, d: Double, text: String)] = [], turns: [Double] = [], time = 0.0
            while 5000 - time * 29 > 0 {
                let d = 5000 - time * 29
                if prompter.update(route: 1, step: 1, type: "off_ramp", instruction: "Take exit 4A", legSpeed: 29, toStep_m: d) != nil { turns.append(time) }
                if let p = c.update(step, warnings: [], traveled_m: time * 29, toStep_m: d, legSpeed: 29, speed_mps: 29, busy: time - (turns.last ?? -100) < 5) { cues.append((time, d, p.text)) }
                time += 1
            }
            XCTAssertEqual(cues.map(\.text), ["Exit right. Signal now."])
            XCTAssertLessThanOrEqual(cues[0].d / 29, NewDriverCoach.exitWithin_s)
            XCTAssertGreaterThan(cues[0].d / 29, 12)
            XCTAssertFalse(turns.contains { $0 > cues[0].time && $0 - cues[0].time < NewDriverCoach.exitClearBefore_s }, "a turn prompt cuts into the cue")
        }
    }

    /// A city street (legSpeed 8 m/s: prompts at 250 m and 60 m), driven at 10 m/s toward a maneuver 1000 m along.
    func drive(level: DriverLevel, type: String = "turn", modifier: String? = "right", warnings: [RoadWarning] = [], alertsOnly: Bool = false,
               muted: Bool = false) -> [(d: Double, text: String, audible: Bool)] {
        var c = NewDriverCoach(); c.level = level; c.alertsOnly = alertsOnly; c.muted = muted
        var turnPrompter = VoicePrompter()
        var out: [(Double, String, Bool)] = []
        var lastTurn = -100.0
        let step = NewDriverCoach.Step(route: 1, step: 1, type: type, modifier: modifier, roundaboutExit: 2, at_m: 1000, inNYC: false)
        var t = 0.0
        while t < 1000 {
            let d = 1000 - t, time = t / 10
            if turnPrompter.update(route: 1, step: 1, type: type, instruction: "Turn right", legSpeed: 8, toStep_m: d) != nil { lastTurn = time }
            if let p = c.update(step, warnings: warnings, traveled_m: t, toStep_m: d, legSpeed: 8, speed_mps: 10, busy: time - lastTurn < 5) {
                out.append((d, p.text, p.audible))
                XCTAssertGreaterThanOrEqual(time - lastTurn, 5, "a cue never follows a turn prompt closer than the quiet gap")
                XCTAssertGreaterThanOrEqual((d - 60) / 10, 11 - 1e-9, "…and leaves room before the next one")
                XCTAssertGreaterThan(d, 60)
            }
            t += 10
        }
        return out
    }

    func testProficientSaysNothing() {
        XCTAssertTrue(drive(level: .proficient, warnings: [warning(.signals, at: 1000), warning(.stop, at: 600)]).isEmpty)
        var a = RoadWarningAnnouncer(); a.coaching = false
        XCTAssertEqual(RoadWarningAnnouncer.text(warning(.schoolZone, at: 500), distance_m: 500), "School zone in a quarter mile")  // unchanged
    }

    func testRightAtTheLightIsCoachedOnceInTheGapAfterTheFirstPrompt() {
        for level in [DriverLevel.newToUS, .beginner] {
            let r = drive(level: level, warnings: [warning(.signals, at: 1000)])
            XCTAssertEqual(r.map(\.text), ["If red, stop. Look for No Turn sign."])
            XCTAssertTrue(r[0].d < 250 && r[0].d > 60)
        }
    }

    func testOneCuePerJunctionAndAStopSignTakesIt() {
        let r = drive(level: .newToUS, type: "turn", modifier: "left", warnings: [warning(.stop, at: 1000, detail: "all")])
        XCTAssertEqual(r.map(\.text), ["All-way stop. Stop fully. Check traffic and people."])
    }

    func testBeginnersGetLightAheadOncePerTrip() {
        let ws = [warning(.signals, at: 600), warning(.signals, at: 900)]
        XCTAssertEqual(drive(level: .beginner, type: "turn", modifier: "straight", warnings: ws).map(\.text), ["Light ahead."])
        XCTAssertTrue(drive(level: .newToUS, type: "turn", modifier: "straight", warnings: ws).isEmpty)
    }

    func testRoundaboutAndMergeAreNotCoachedInsideTheEntry() {
        for (t, line) in [("roundabout", "Roundabout. Yield, take the second exit."), ("merge", "Merging. Match traffic speed. Signal.")] {
            let r = drive(level: .newToUS, type: t, modifier: nil)
            XCTAssertEqual(r.map(\.text), [line]); XCTAssertGreaterThan(r[0].d, 60)
        }
    }

    func testAlertsOnlyDropsTurnCuesAndMuteIsSilentButConsumed() {
        XCTAssertTrue(drive(level: .newToUS, modifier: "left", alertsOnly: true).isEmpty)
        XCTAssertEqual(drive(level: .newToUS, modifier: "left", muted: true).map(\.audible), [false])
    }

    func testNoGapMeansNoCue() {  // prompts 250 m and 60 m apart at 30 m/s leave under 11 s: the cue is dropped, not spoken late
        var c = NewDriverCoach(); c.level = .newToUS
        let step = NewDriverCoach.Step(route: 1, step: 1, type: "turn", modifier: "left", roundaboutExit: nil, at_m: 1000, inNYC: false)
        var said = 0, t = 0.0
        while t < 1000 { if c.update(step, warnings: [], traveled_m: t, toStep_m: 1000 - t, legSpeed: 8, speed_mps: 30, busy: false) != nil { said += 1 }; t += 30 }
        XCTAssertEqual(said, 0)
    }

    func testRailCrossingAndSchoolZoneUseTheCoachingWordsOnlyWhenCoached() {
        var a = RoadWarningAnnouncer(); a.coaching = true
        var sel = RoadWarnings.Selection(); sel.inView = [warning(.railCrossing, at: 300)]
        XCTAssertEqual(a.update(sel, traveled_m: 0, toStep_m: 5000, legSpeed: 25, speed_mps: 25, busy: false)?.text, "Railroad crossing. Look both ways.")
        var b = RoadWarningAnnouncer()
        XCTAssertEqual(b.update(sel, traveled_m: 0, toStep_m: 5000, legSpeed: 25, speed_mps: 25, busy: false)?.text, "Railroad crossing in 1000 feet")
    }
}

/// What whole simulated drives showed (guidance audit): cues two seconds apart, the same words twice.
final class NewDriverCueSpacingTests: XCTestCase {
    private func warning(_ kind: RoadWarning.Kind, at: Double) -> RoadWarning {
        RoadWarning(kind: kind, at_m: at, location: GeoPoint(latitude: 36 + at / 111_195, longitude: -78.9))
    }
    /// A long quiet road at 10 m/s, one fix a second, a turn far ahead: (where the car was, what it heard).
    private func drive(_ ws: [RoadWarning]) -> [(t: Double, text: String)] {
        var c = NewDriverCoach(); c.level = .newToUS
        let step = NewDriverCoach.Step(route: 1, step: 1, type: "turn", modifier: "straight", roundaboutExit: nil, at_m: 3000, inNYC: false)
        var out: [(Double, String)] = []
        for t in stride(from: 0.0, to: 1500, by: 10) {
            if let p = c.update(step, warnings: ws, traveled_m: t, toStep_m: 3000 - t, legSpeed: 10, speed_mps: 10, busy: false) { out.append((t, p.text)) }
        }
        return out
    }

    func testCuesAreSpacedAndTheSameStopWordsWaitForTheFirstSignToBePassed() {
        let r = drive([warning(.stop, at: 500), warning(.stop, at: 560)])
        XCTAssertEqual(r.map(\.text), ["Stop sign ahead. Stop fully.", "Stop sign ahead. Stop fully."])
        XCTAssertGreaterThanOrEqual(r[1].t, 500)
        let mixed = drive([warning(.giveWay, at: 500), warning(.stop, at: 540)])
        XCTAssertEqual(mixed.count, 2)
        XCTAssertGreaterThanOrEqual(mixed[1].t - mixed[0].t, 60)
    }

    func testARoundaboutKeepsItsOwnCueAtItsYieldSign() {
        var c = NewDriverCoach(); c.level = .beginner
        let step = NewDriverCoach.Step(route: 1, step: 1, type: "roundabout", modifier: nil, roundaboutExit: 2, at_m: 600, inNYC: false)
        var heard: [String] = []
        for t in stride(from: 0.0, to: 600.0, by: 10) {
            if let p = c.update(step, warnings: [warning(.giveWay, at: 590)], traveled_m: t, toStep_m: 600 - t, legSpeed: 10, speed_mps: 10, busy: false) { heard.append(p.text) }
        }
        XCTAssertEqual(heard, ["Roundabout. Yield, take the second exit."])
    }

    func testARunOfSpeedBumpsIsSaidOnce() {
        XCTAssertEqual(drive([500, 580, 660, 740].map { warning(.calming, at: $0) }).map(\.text), ["Speed bump ahead. Slow down."])
    }

    func testACueLeavesABreathAfterOtherSpeech() {
        var c = NewDriverCoach(); c.level = .newToUS
        let step = NewDriverCoach.Step(route: 1, step: 1, type: "turn", modifier: "straight", roundaboutExit: nil, at_m: 3000, inNYC: false)
        let ws = [warning(.stop, at: 500)]
        let said = (0..<8).map { i in c.update(step, warnings: ws, traveled_m: 300 + Double(i) * 10, toStep_m: 2700 - Double(i) * 10, legSpeed: 10, speed_mps: 10, busy: i < 3) != nil }
        XCTAssertEqual(said.firstIndex(of: true), 5)  // busy on fixes 0-2, then two fixes of quiet
    }
}
