import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

final class MomentCoachTests: XCTestCase {
    struct Said { var time: Double, d: Double, cue: MomentCoach.Cue?, plan: String?, card: CoachCard?, zone: ClosedRange<Double>? }

    /// Drives `length` metres at `speed`, a fix a second, talking for as long as the words take. `stopAt`: waits there for 10 s.
    /// `plans`: what the turn voice wants to say, by the distance along the route.
    private func drive(_ moments: [DriveMoment], level: DriverLevel = .beginner, alertsOnly: Bool = false, speed: Double = 11, length: Double = 1200, stopAt: Double? = nil,
                       plans: [(at: Double, text: String, step: Int, arrival: Bool)] = [], lanes: (Double) -> Int? = { _ in nil }, offset: Double = 2, coach given: MomentCoach? = nil) -> [Said] {
        var c = given ?? MomentCoach(); c.level = level; c.alertsOnly = alertsOnly
        var out: [Said] = [], t = 0.0, time = 0.0, quiet = 0.0, left = plans, waited = 0.0
        while t < length {
            c.follow(route: 1, now: time, moments: moments)
            var plan: SpokenPrompt?, step: Int?, arrival = false
            if let p = left.first, t >= p.at { plan = SpokenPrompt(text: p.text, audible: true); step = p.step; arrival = p.arrival; left.removeFirst() }
            let stopped = stopAt.map { t >= $0 && waited < 10 } ?? false
            let o = c.update(traveled_m: t, speed_mps: stopped ? 0 : speed, now: time, speaking: time < quiet, plan: plan, planStep: step, arrival: arrival,
                             step: 1, offset_m: offset, lanesToMove: lanes(t))
            if o.cue != nil || o.plan != nil {
                XCTAssertFalse(o.cue != nil && o.plan != nil, "two voices at once")
                XCTAssertTrue(arrival || level != .beginner || time >= quiet, "spoken over the last line")
                quiet = time + Double((o.cue?.line ?? o.plan?.text ?? "a").split(separator: " ").count) / 2.5
                out.append(Said(time: time, d: 1000 - t, cue: o.cue, plan: o.plan?.text, card: c.card, zone: c.slowZone))
            }
            if stopped { waited += 1 } else { t += speed }
            time += 1
        }
        return out
    }
    private func beats(_ s: [Said]) -> [String] { s.map { $0.cue?.beat.rawValue ?? "plan" } }

    func testTheBeatsOfARightTurnAtALight() {
        let s = drive([moment(.turn, .right, .light)], stopAt: 990)
        XCTAssertEqual(beats(s), ["ready", "look", "standing", "moving", "onTrack"])
        XCTAssertEqual(s.map(\.cue?.sound), [.ready, .lookRight, nil, .lookRight, .onTrack])
        XCTAssertEqual(s[0].d / 11, 9.5, accuracy: 1.1); XCTAssertEqual(s[1].d / 11, 5, accuracy: 1.1)
        XCTAssertEqual(s[1].cue?.line, "Watch for people crossing, then cars from the left.")
        XCTAssertNil(s[3].cue?.line)                       // moving off: sounds only
        XCTAssertLessThan(s[4].d, -25)                     // nothing in the turn itself
        XCTAssertEqual(s[0].card, .act(.signalRight, title: "Signal right", note: "Slow down"))
        XCTAssertEqual(s[1].card, .checks(s[1].cue!.checks, .rightTurn))
        XCTAssertNil(s[4].card)                            // the card went with the turn
        XCTAssertEqual(s[0].zone?.upperBound, 1000); XCTAssertNil(s[4].zone)
    }

    func testHighwayMomentsAreToldEarlierAndHaveNoSlowZone() {
        for k in [DriveMoment.Kind.exit, .merge, .split] {
            let s = drive([moment(k, .right)], speed: 29, length: 1300)
            XCTAssertEqual(beats(s).prefix(2), ["ready", "look"])
            XCTAssertEqual(s[0].d / 29, 14, accuracy: 1.1); XCTAssertEqual(s[1].d / 29, 7, accuracy: 1.1)
            XCTAssertNil(s[0].zone)  // nobody should brake on the highway for an exit
        }
    }

    /// The last turn prompt gives way to "get ready", which says the same turn; one with a distance or a road to follow is kept.
    func testTheLastTurnPromptIsReplaced() {
        let s = drive([moment(.turn, .left)], plans: [(at: 700, text: "In 800 feet, turn left onto Main Street", step: 1, arrival: false), (at: 940, text: "Turn left onto Main Street", step: 1, arrival: false)])
        XCTAssertEqual(s.compactMap(\.plan), ["In 800 feet, turn left onto Main Street"])
        let other = drive([moment(.turn, .left)], plans: [(at: 300, text: "Keep straight onto Elm Street", step: 7, arrival: false)])
        XCTAssertEqual(other.compactMap(\.plan), ["Keep straight onto Elm Street"])  // not a coached maneuver
    }

    /// A turn prompt that falls due just before a beat waits for its end; one with a distance is dropped before it is wrong. An arrival never waits.
    func testAPromptWaitsForRoom() {
        let ready_m = 1000 - 11 * 9.0
        let late = drive([moment(.turn, .left)], plans: [(at: ready_m - 22, text: "In 800 feet, turn right onto Elm Street", step: 2, arrival: false)])
        XCTAssertTrue(late.compactMap(\.plan).isEmpty)
        let arrival = drive([moment(.turn, .left)], plans: [(at: ready_m - 22, text: "You have arrived", step: 2, arrival: true)])
        XCTAssertEqual(arrival.compactMap(\.plan), ["You have arrived. Signal before you pull over."])
    }

    func testTwoTurnsCloseTogetherStillSayWhichWay() {
        let s = drive([moment(.turn, .left, at: 1000, step: 1), moment(.turn, .right, at: 1035, step: 2)])
        let lines = s.compactMap(\.cue?.line)
        XCTAssertTrue(lines[0].contains("turn left, then turn right."), "\(lines)"); XCTAssertTrue(lines.contains { $0.hasPrefix("Turn right.") }, "\(lines)")
    }

    /// Two that come at once are told together before the first, and the second still says its way.
    func testTwoTurnsCloseTogetherAreToldTogether() {
        let s = drive([moment(.turn, .left, at: 1000, step: 1), moment(.turn, .left, at: 1070, step: 2)])
        XCTAssertEqual(s.first?.cue?.line, "In 400 feet, turn left, then turn left again. Signal, and slow down.")
        let apart = drive([moment(.turn, .left, at: 1000, step: 1), moment(.turn, .left, at: 1150, step: 2)])
        XCTAssertFalse(apart.first?.cue?.line?.contains("then") ?? true)
    }

    /// The street is named at the turn, unless the prompt before it has just named it.
    func testTheStreetIsNamedOnce() {
        var m = moment(.turn, .left); m.onto = "Main Street"
        XCTAssertTrue(drive([m]).first!.cue!.line!.contains("turn left onto Main Street."))
        let named = drive([m], plans: [(at: 760, text: "In 800 feet, turn left onto Main Street", step: 1, arrival: false)])
        XCTAssertFalse(named.first { $0.cue?.beat == .ready }!.cue!.line!.contains("Main Street"))
        XCTAssertEqual(drive([m], plans: [(at: 100, text: "In 1.5 miles, turn left onto Main Street", step: 1, arrival: false)]).first?.plan, "In 1 and a half miles, turn left onto Main Street")
        let longAgo = drive([m], plans: [(at: 100, text: "In half a mile, turn left onto Main Street", step: 1, arrival: false)])
        XCTAssertTrue(longAgo.first { $0.cue?.beat == .ready }!.cue!.line!.contains("Main Street"))
    }

    /// "Get ready" is over before "look" is due, however long the street's name is.
    func testALongLineStartsSoonerAndLeavesRoomForWhereToLook() {
        var m = moment(.turn, .right, .light); m.onto = "West Lake Sammamish Parkway Southeast"
        for v in [6.0, 11, 18, 24] {
            let s = drive([m], speed: v)
            XCTAssertEqual(beats(s).prefix(2), ["ready", "look"], "\(v)")
            XCTAssertGreaterThan(s[1].d / v, 3.4, "\(v)")
        }
    }

    /// The same lesson is said whole three times on a drive, then in its short form. The card keeps its words.
    func testWordsGetShorterAsTheDriveGoesOn() {
        let turns = (1...5).map { moment(.turn, .right, at: Double($0) * 1000, step: $0) }
        let s = drive(turns, length: 5200), looks = s.compactMap(\.cue).filter { $0.beat == .look }
        XCTAssertEqual(looks.count, 5)
        XCTAssertEqual(looks[2].line, "Watch for people crossing, then cars from the left."); XCTAssertEqual(looks[3].line, "People, then cars from the left.")
        XCTAssertEqual(looks[0].checks.map(\.label), looks[4].checks.map(\.label))
        for l in looks { for k in l.checks { XCTAssertTrue(l.line!.contains(k.words)) } }  // the app lights a check when it hears its words
        XCTAssertTrue(s.compactMap(\.cue).filter { $0.beat == .ready }.last!.line!.hasSuffix("turn right. Signal."))
    }

    /// Slowing down belongs on the ramp, not on the highway, and is said there only to a car that is still fast.
    func testTheSpeedOfAnExitRampIsToldOnTheRamp() {
        let fast = drive([moment(.exit, .right)], speed: 27, length: 1600)
        XCTAssertEqual(fast.last?.cue?.line, CoachScript.rampSpeed); XCTAssertLessThan(fast.last!.d, -150)
        XCTAssertNil(drive([moment(.exit, .right)], speed: 13, length: 1600).last?.cue?.line)
        XCTAssertNil(drive([moment(.exit, .right), moment(.turn, .right, .light, at: 1330, step: 2)], speed: 27, length: 1300).last { $0.cue?.beat == .onTrack }?.cue?.line)  // no room
    }

    /// At the start of a drive the car is slow but soon will not be: a line that fits only at this speed would run into "look".
    func testTheFirstTurnOfADriveGetsAShortLine() {
        var c = MomentCoach(); c.level = .beginner
        var m = moment(.turn, .left, at: 59); m.endOfRoad = true
        c.follow(route: 1, now: 0, moments: [m])
        XCTAssertEqual(c.update(traveled_m: 0, speed_mps: 5.4, now: 3, speaking: false).cue?.line, "Turn left. Signal, and slow down.")
    }

    func testStandingInALineOfCarsIsToldOnce() {
        let s = drive([moment(.turn, .left, .light)], stopAt: 960)
        XCTAssertEqual(beats(s).filter { $0 == "standing" }.count, 1)
        XCTAssertFalse(beats(drive([moment(.turn, .left, .light)], stopAt: 700)).contains("standing"))  // a jam far from the light
        XCTAssertFalse(beats(drive([moment(.turn, .left)], stopAt: 990)).contains("standing"))          // no light: nothing to add
    }

    func testAllWayStopLooksLeftRightLeftWhileStanding() {
        let s = drive([moment(.stop, .both, .allWay, step: nil)], stopAt: 990)
        XCTAssertEqual(beats(s), ["ready", "look", "standing"])  // no "on track": it is not a turn
        XCTAssertEqual(s[0].cue?.sound, .slow)
        XCTAssertEqual(s[2].cue?.checks.map(\.side), [.left, .right, .left])
        XCTAssertEqual(s[2].card, .checks(CoachScript.stopLook, .stopLook))
    }

    func testLightsDrivenStraightThrough() {
        let s = drive([200, 320, 500, 900].map { moment(.light, .both, at: $0, step: nil) })
        XCTAssertEqual(s.map(\.cue?.line), [CoachScript.firstLight, nil, nil])  // the first in words, then sounds, not one on top of the other
        XCTAssertTrue(zip(s, s.dropFirst()).allSatisfy { $1.time - $0.time > MomentCoach.lightsApart_s })
        XCTAssertTrue(s.allSatisfy { $0.card == nil })
    }

    func testLaneMoveIsToldOnceThenWhereToLook() {
        let s = drive([], lanes: { $0 > 300 ? 1 : nil })
        XCTAssertEqual(s.compactMap(\.cue?.line), ["Get ready to move one lane right. Signal first.", "Check your mirror, then look over your right shoulder."])
        XCTAssertEqual(s[1].cue?.sound, .lookRight)
    }

    /// A lane move right after "mirror, then over your shoulder" for the same side does not say the check again.
    func testALaneMoveJustAfterTheShoulderCheckDoesNotRepeatIt() {
        let same = drive([moment(.split, .right)], speed: 29, length: 1100, lanes: { $0 > 820 ? 1 : nil })
        XCTAssertEqual(same.compactMap(\.cue?.line), ["The road splits ahead. Keep right.", "Check your mirror, then look over your right shoulder.", "Get ready to move one lane right. Signal first."])
        let other = drive([moment(.split, .right)], speed: 29, length: 1100, lanes: { $0 > 820 ? -1 : nil })
        XCTAssertEqual(other.compactMap(\.cue?.line).suffix(2), ["Get ready to move one lane left. Signal first.", "Check your mirror, then look over your left shoulder."])
    }

    /// One place at a time: a left split right after a right-hand exit is not said, or shown, before the exit is behind the car.
    func testTheNextPlaceWaitsUntilTheOneBeforeItIsPassed() {
        for (gap, words) in [(350.0, "The road splits ahead. Keep left."), (150.0, "Keep left. Check your mirror, then look over your left shoulder.")] {
            let s = drive([moment(.exit, .right), moment(.split, .left, at: 1000 + gap, step: 2)], speed: 25, length: 1500)
            XCTAssertEqual(s.compactMap(\.cue?.line).prefix(3), ["Your exit is next. Signal right." + (gap < 250 ? " Then keep left." : ""), "Check your mirror, then look over your right shoulder.", words])
            for x in s where x.d > 1 { XCTAssertNotEqual(x.card, .act(.signalLeft, title: "Keep left", note: "The road splits")) }
            XCTAssertLessThanOrEqual(s.first { $0.cue?.line == words }!.d, 1)
        }
        let turns = drive([moment(.turn, .right), moment(.turn, .left, at: 1040, step: 2)], speed: 8, length: 1200)
        XCTAssertEqual(turns.compactMap(\.cue?.line).last, "Turn left. Watch for oncoming cars, then people crossing.")
    }

    func testADistancePromptForAPlaceAlreadyToldIsDropped() {
        let m = moment(.merge)
        XCTAssertEqual(drive([m], speed: 20, plans: [(735, "In 800 feet, merge onto I-40 east", 1, false)]).compactMap(\.plan), [])
        XCTAssertEqual(drive([m], speed: 20, plans: [(300, "In half a mile, merge onto I-40 east", 1, false)]).compactMap(\.plan).count, 1)
    }

    func testOnTrackOnlyOnTheRoute() {
        XCTAssertEqual(beats(drive([moment(.turn, .left)])).last, "onTrack")
        XCTAssertFalse(beats(drive([moment(.turn, .left)], offset: 30)).contains("onTrack"))
    }

    func testAMissedTurnIsCalmAndTheNewRouteDoesNotRepeatThePlace() {
        var c = MomentCoach(); c.level = .beginner
        let m = moment(.turn, .left)
        c.follow(route: 1, now: 0, moments: [m])
        XCTAssertNotNil(c.update(traveled_m: 910, speed_mps: 11, now: 0, speaking: false).cue)
        c.offRoute(missed: true, now: 12)
        XCTAssertEqual(c.card, CoachScript.missedCard); XCTAssertNil(c.slowZone)
        XCTAssertNil(c.update(traveled_m: 950, speed_mps: 11, now: 12.5, speaking: false).cue)  // the old route is not spoken of any more
        c.follow(route: 2, now: 13, moments: [m])
        XCTAssertEqual(c.card, CoachScript.missedCard)  // stays long enough to read
        XCTAssertNil(c.update(traveled_m: 910, speed_mps: 11, now: 20, speaking: false).cue)
        XCTAssertNil(c.card)
        c.follow(route: 3, now: 60, moments: [m])       // round the block and back: a new visit
        XCTAssertNotNil(c.update(traveled_m: 910, speed_mps: 11, now: 60, speaking: false).cue)
    }

    func testNoNewRouteStillTakesTheMissedCardDown() {  // offline: every fix stays off the route
        var c = MomentCoach(); c.level = .beginner
        c.follow(route: 1, now: 0, moments: [moment(.turn, .left)])
        c.offRoute(missed: true, now: 10); c.offRoute(missed: false, now: 11)
        XCTAssertEqual(c.card, CoachScript.missedCard)
        c.offRoute(missed: false, now: 15)
        XCTAssertNil(c.card)
        c.backOnRoute()
        XCTAssertNotNil(c.update(traveled_m: 910, speed_mps: 11, now: 20, speaking: false).cue)
    }

    // MARK: levels and settings

    func testProficientIsUntouched() {
        let s = drive([moment(.turn, .right, .light)], level: .proficient, stopAt: 990, plans: [(at: 940, text: "Turn right onto Main Street", step: 1, arrival: false)], lanes: { _ in 1 })
        XCTAssertEqual(beats(s), ["plan"]); XCTAssertNil(s[0].card)
    }

    func testNewToUSHearsOnlyWhatIsDifferentHere() {
        let plan = [(at: 940.0, text: "Turn right onto Main Street", step: 1, arrival: false)]
        let light = drive([moment(.turn, .right, .light)], level: .newToUS, stopAt: 990, plans: plan)
        XCTAssertEqual(beats(light), ["plan", "standing"])  // its turn prompts stay as they are
        XCTAssertEqual(beats(drive([moment(.stop, .both, .allWay, step: nil)], level: .newToUS, stopAt: 990)), ["look"])
        for m in [moment(.turn, .left), moment(.exit, .right), moment(.merge), moment(.roundabout), moment(.rail, step: nil), moment(.school, step: nil), moment(.light, step: nil), moment(.stop, .both, .stop, step: nil)] {
            XCTAssertTrue(drive([m], level: .newToUS, stopAt: 990).isEmpty, "\(m.kind)")
        }
    }

    func testAlertsOnlyKeepsTheSoundsOfATurnAndTheWordsOfASign() {
        let turn = drive([moment(.turn, .right)], alertsOnly: true)
        XCTAssertEqual(beats(turn).prefix(2), ["ready", "look"]); XCTAssertTrue(turn.allSatisfy { $0.cue?.line == nil && $0.cue?.sound != nil })
        XCTAssertNotNil(drive([moment(.rail, step: nil)], alertsOnly: true).first?.cue?.line)
    }

    func testRoadWarningsKeepOutOfItsWay() {
        var c = MomentCoach(); c.level = .beginner
        c.follow(route: 1, now: 0, moments: [moment(.turn, .right)])
        XCTAssertEqual(c.roomBefore(traveled_m: 1000 - 11 * 9 - 33, speed_mps: 11), 1.95, accuracy: 0.1)  // this line takes 4 s, so it starts 10 s before the turn
        c.level = .newToUS
        XCTAssertEqual(c.roomBefore(traveled_m: 900, speed_mps: 11), .infinity)
        var a = RoadWarningAnnouncer(), sel = RoadWarnings.Selection()
        sel.inView = [RoadWarning(kind: .railCrossing, at_m: 300, location: GeoPoint(latitude: 35.9, longitude: -79))]
        a.coached = [.railCrossing, .schoolZone]
        XCTAssertNil(a.update(sel, traveled_m: 0, toStep_m: 5000, legSpeed: 25, speed_mps: 25, busy: false))  // the coach tells a Beginner
        a.coached = []
        XCTAssertEqual(a.update(sel, traveled_m: 0, toStep_m: 5000, legSpeed: 25, speed_mps: 25, busy: false)?.text, "Railroad crossing in 1000 feet")
    }
}
