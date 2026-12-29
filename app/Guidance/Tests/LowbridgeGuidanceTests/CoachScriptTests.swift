import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

func recordedRoute(_ name: String) throws -> Route {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).route.json")
    return try JSONDecoder().decode(Route.self, from: Data(contentsOf: file))
}

func moment(_ kind: DriveMoment.Kind, _ side: CoachSide = .both, _ control: DriveMoment.Control = .none, at: Double = 1000, step: Int? = 1) -> DriveMoment {
    var m = DriveMoment(kind: kind, at_m: at, step: step, place: "\(kind)\(at)"); m.side = side; m.control = control; return m
}

final class CoachScriptTests: XCTestCase {
    /// Every moment the map can describe.
    var all: [DriveMoment] {
        var out: [DriveMoment] = []
        let kinds: [DriveMoment.Kind] = [.turn, .uTurn, .roundabout, .exit, .ramp, .merge, .split, .stop, .yield, .light, .rail, .school, .bump]
        for k in kinds { for side in [CoachSide.left, .right] { for c in [DriveMoment.Control.none, .light, .stop, .allWay, .yield] { for flags in 0..<8 {
            var m = moment(k, side, c); m.slight = flags & 1 != 0; m.endOfRoad = flags & 2 != 0; m.inNYC = flags & 4 != 0; m.roundaboutExit = flags == 0 ? nil : flags; m.exitNumber = flags & 1 == 0 ? "" : "133A-B"
            out.append(m)
        } } } }
        return out
    }

    /// Everything "get ready" can say at `m`, near and far, with and without a name and a turn that follows.
    func readyLines(_ m: DriveMoment) -> [String] {
        var named = m; named.onto = "Painters Mill Road"; named.sign = "for I 40 east"; named.lightBefore = true
        return [m, named].flatMap { m in [nil, 30, 90, 800].flatMap { d in [nil, "turn left again"].flatMap { then in [false, true].flatMap { CoachScript.lines(for: m, d: d, name: true, then: then, brief: $0) } } } }
    }

    /// The app never tells a driver that it is safe, clear or their turn to go: only what to do with the car and where to look.
    func testNoLineOrCardSaysItIsSafeToGo() {
        var lines = Set([CoachScript.firstLight, CoachScript.missed, CoachScript.rampSpeed, CoachScript.pullOver] + [-3, -1, 1, 2].map(CoachScript.laneMove))
        func add(_ c: CoachCard?) {
            switch c { case .act(_, let t, let n), .notice(_, let t, let n): lines.formUnion([t, n]); case .checks(let cs, _): lines.formUnion(cs.map(\.label)); case nil: break }
        }
        for m in all {
            let s = CoachScript(m)
            lines.formUnion([s.ready?.line, s.standing?.line, s.order].compactMap { $0 } + (s.look + (s.standing?.checks ?? [])).flatMap { [$0.words, $0.brief.words] } + readyLines(m))
            add(s.ready?.card); add(s.standing?.card); add(.checks(s.look, s.picture))
        }
        XCTAssertGreaterThan(lines.count, 60)
        for l in lines {
            for bad in ["safe", "clear", "you can go", "go now", "go ahead", "your turn", "all good"] { XCTAssertFalse(l.lowercased().contains(bad), l) }
            XCTAssertLessThanOrEqual(l.split(separator: " ").count, 18, l)  // 7 seconds of speech; only a turn with its street comes near it, and only where there is time
        }
    }

    func testLinesSaidWhileMovingAreShortAndEveryCheckHasFewWords() {
        for m in all {
            let s = CoachScript(m)
            XCTAssertLessThanOrEqual((s.look.map(\.words).joined(separator: " ")).split(separator: " ").count, 10)
            for c in s.look { XCTAssertLessThanOrEqual(c.brief.words.count, c.words.count) }
            let all = readyLines(m)
            XCTAssertLessThanOrEqual((s.ready?.line ?? "").split(separator: " ").count, 12, s.ready?.line ?? "")
            XCTAssertEqual(all.isEmpty, s.ready?.line == nil)
            for d in [nil, 90.0] {  // best first, and each one after it shorter
                let n = CoachScript.lines(for: m, d: d, name: true, then: "turn left").map { $0.split(separator: " ").count }
                XCTAssertEqual(n, n.sorted(by: >)); XCTAssertEqual(Set(n).count, n.count)
            }
            for c in s.look { XCTAssertLessThanOrEqual(c.label.split(separator: " ").count, 5, c.label) }
            XCTAssertLessThanOrEqual(s.look.count, 2)  // two checks: what fits in five seconds
            if !s.look.isEmpty, s.look.count > 1 { XCTAssertEqual(s.picture.steps, 2, "\(s.picture)") }
        }
        XCTAssertEqual(CoachPicture.stopLook.steps, CoachScript.stopLook.count)
    }

    private func ready(_ m: DriveMoment, d: Double? = nil, name: Bool = false, then: String? = nil) -> String? { CoachScript.lines(for: m, d: d, name: name, then: then).first }
    private func look(_ m: DriveMoment) -> String { CoachScript(m).look.map(\.words).joined(separator: " ") }

    func testTheWords() {
        XCTAssertEqual(ready(moment(.turn, .right, .light)), "At the light, turn right. Signal, and slow down.")
        XCTAssertEqual(look(moment(.turn, .right, .light)), "Watch for people crossing, then cars from the left.")
        XCTAssertEqual(CoachScript(moment(.turn, .right, .light)).standing?.line, "If it's red, look for a No Turn on Red sign. Not sure? Wait for green.")
        XCTAssertEqual(look(moment(.turn, .left, .light)), "Watch for oncoming cars, then people crossing.")
        XCTAssertEqual(CoachScript(moment(.turn, .left, .light)).standing?.line, "On a green light with no arrow, oncoming cars go first.")
        XCTAssertNil(CoachScript(moment(.turn, .right)).standing)
        XCTAssertEqual(ready(moment(.stop, .both, .allWay)), "All-way stop ahead. Slow down.")
        XCTAssertEqual(look(moment(.stop, .both, .allWay)), "Stop fully. Whoever stopped first goes first.")
        XCTAssertEqual(CoachScript(moment(.stop, .both, .allWay)).standing?.line, "Look left, then right, then left again.")
        XCTAssertEqual(look(moment(.turn, .left, .stop)), "Stop fully, then look left, right, and left again.")  // the sign's order, whichever way the car goes on
        XCTAssertEqual(ready(moment(.exit, .right)), "Your exit is next. Signal right.")
        var exit = moment(.exit, .right); exit.exitNumber = "33A-B"  // the number is what the signs show
        XCTAssertEqual(ready(exit), "Exit 33 A through B is next. Signal right.")
        XCTAssertEqual(CoachScript(exit).ready?.card, .act(.signalRight, title: "Signal right", note: "Exit 33A-B is next"))
        XCTAssertEqual(look(moment(.exit, .right)), "Check your mirror, then look over your right shoulder.")
        XCTAssertEqual(ready(moment(.merge)), "You'll merge soon. Signal left, and match the speed of traffic.")
        XCTAssertEqual(look(moment(.rail)), "Look both ways, and never stop on the tracks.")
        XCTAssertEqual(CoachScript.laneMove(1), "Get ready to move one lane right. Signal first.")  // the mirror comes before the move
        XCTAssertEqual(CoachScript.laneMove(-2), "Get ready to move two lanes left. Signal first.")
        XCTAssertNil(CoachScript(moment(.bump)).ready?.line)  // a sound and a picture only
    }

    func testVariants() {
        var m = moment(.turn, .left, .light); m.endOfRoad = true
        XCTAssertEqual(look(m), "Look both ways for cars, then for people crossing.")  // at a T nobody is oncoming
        XCTAssertNil(CoachScript(m).standing)
        m = moment(.turn, .right, .light); m.inNYC = true
        XCTAssertEqual(CoachScript(m).standing?.line, "New York City has no right on red. Wait for green.")
        m = moment(.turn, .right); m.slight = true
        XCTAssertEqual(ready(m), "Bear right. Signal, and slow down.")
        m = moment(.roundabout); m.roundaboutExit = 2
        XCTAssertEqual(ready(m), "At the roundabout, take the second exit. Slow down.")
        let straight = moment(.ramp)  // most ramps: nothing to signal
        XCTAssertEqual(ready(straight), "Take the ramp ahead."); XCTAssertEqual(CoachScript(straight).ready?.card, .act(.ahead, title: "Take the ramp", note: "Straight ahead"))
        XCTAssertEqual(ready(moment(.ramp, .right)), "Take the ramp on the right.")
    }

    /// The place comes first, so that nobody turns at the first opening after "turn right". What the driver can see is better than a distance.
    func testThePlaceComesFirst() {
        var m = moment(.turn, .right); m.onto = "Painters Mill Road"
        XCTAssertEqual(CoachScript.lines(for: m, d: 92, name: true), ["In 300 feet, turn right onto Painters Mill Road. Signal, and slow down.", "In 300 feet, turn right. Signal, and slow down.", "Turn right. Signal, and slow down."])
        XCTAssertEqual(ready(m, d: 30), "Just ahead, turn right. Signal, and slow down.")
        XCTAssertEqual(CoachScript.lines(for: m, d: 92, metric: true).first, "In \(MetricSpeech.distance(92)), turn right. Signal, and slow down.")
        m.endOfRoad = true
        XCTAssertEqual(ready(m, d: 92), "At the end of the road, turn right. Signal, and slow down.")
        for (c, place) in [(DriveMoment.Control.light, "At the light"), (.stop, "At the stop sign"), (.allWay, "At the stop sign"), (.yield, "At the yield sign")] {
            m.control = c
            XCTAssertEqual(ready(m, d: 92), "\(place), turn right. Signal, and slow down.")
        }
        // another light comes first: "at the light" would be taken for that one, so the distance and the street tell which it is
        m.control = .light; m.endOfRoad = false; m.lightBefore = true
        XCTAssertEqual(ready(m, d: 92), "In 300 feet, turn right onto Painters Mill Road. Signal, and slow down.")
    }

    func testTheNextTurnIsToldWithThisOneWhenItComesAtOnce() {
        let again = CoachScript.then(moment(.turn, .left, at: 1080, step: 2), after: moment(.turn, .left))
        XCTAssertEqual(again, "turn left again")
        XCTAssertEqual(CoachScript.then(moment(.turn, .right, at: 1080, step: 2), after: moment(.turn, .left)), "turn right")
        XCTAssertNil(CoachScript.then(moment(.rail, at: 1080, step: nil), after: moment(.turn, .left)))
        XCTAssertEqual(ready(moment(.turn, .left), d: 92, name: true, then: again), "In 300 feet, turn left, then turn left again. Signal, and slow down.")
        var exit = moment(.exit, .right); exit.exitNumber = "12"
        XCTAssertEqual(ready(exit, then: "keep left"), "Exit 12 is next. Signal right. Then keep left.")
    }

    func testSignsAreNamedInWordsThatAreShortEnough() {
        var m = moment(.exit, .right); m.sign = "for I 59 south"
        XCTAssertEqual(CoachScript.lines(for: m, name: true), ["Your exit is next, for I 59 south. Signal right.", "Your exit is next. Signal right."])
        m.exitNumber = "12"
        XCTAssertEqual(CoachScript.lines(for: m, name: true), ["Exit 12 is next. Signal right."])  // the number is on the sign too
        m = moment(.split, .left); m.sign = "for I 5 south"
        XCTAssertEqual(ready(m, name: true), "The road splits ahead. Keep left for I 5 south.")
        XCTAssertEqual(ready(m), "The road splits ahead. Keep left.")
    }

    /// Names as the recorded routes have them: spoken words, and never a whole sign.
    func testNamesOnRecordedRoutes() throws {
        var streets = 0
        for name in ["chapelhill-greensboro", "durham-raleigh", "raleigh-cary"] {
            let r = try recordedRoute(name)
            for m in DriveMoment.all(maneuvers: r.maneuvers, warnings: RoadWarnings.all(route: r, vehicle: nil, cameras: true)) {
                for n in [m.onto, m.sign] { XCTAssertFalse(n.contains(" / "), n); XCTAssertFalse(n.contains(" then "), n); XCTAssertLessThanOrEqual(n.split(separator: " ").count, 10, n) }
                if m.kind == .turn, !m.onto.isEmpty { streets += 1; XCTAssertTrue(r.maneuvers[m.step!].instruction.contains(" onto ")) }
            }
        }
        XCTAssertGreaterThan(streets, 5)
    }

    /// The sound comes from the side to check: a mirror check on the side the car moves to, a merge on the left.
    func testTheSideOfEachCheck() {
        XCTAssertEqual(CoachScript(moment(.turn, .right)).look.map(\.side), [.right, .left])
        XCTAssertEqual(CoachScript(moment(.exit, .right)).look.map(\.side), [.right, .right])
        XCTAssertEqual(CoachScript(moment(.exit, .left)).look.map(\.side), [.left, .left])
        XCTAssertEqual(CoachScript(moment(.merge)).look.map(\.side), [.left, .left])
        XCTAssertEqual(CoachScript(moment(.merge, .left)), CoachScript(moment(.merge)))
        let fromLeft = CoachScript(moment(.merge, .right))  // a ramp that joins from the left: the road is on the right
        XCTAssertEqual(fromLeft.look.map(\.side), [.right, .right]); XCTAssertEqual(fromLeft.picture, .shoulderRight)
        XCTAssertEqual(fromLeft.ready?.line, "You'll merge soon. Signal right, and match the speed of traffic.")
        XCTAssertEqual(fromLeft.ready?.card, .act(.signalRight, title: "Signal right", note: "Match their speed"))
        XCTAssertEqual(CoachScript(moment(.rail)).look.first?.side, .both)
    }

    /// A ramp from the right runs towards the road, then turns right to follow it: the engine writes "slight_right", and the road is on the left.
    func testMergeSideIsTheSideOfTheRoadBeingJoined() {
        XCTAssertEqual(DriveMoment.mergeSide(before: 60, after: 85), .left)     // slight right
        XCTAssertEqual(DriveMoment.mergeSide(before: 85, after: 60), .right)    // slight left: a left entrance
        XCTAssertEqual(DriveMoment.mergeSide(before: 90, after: 90), .left)     // straight: nearly always from the right
        XCTAssertEqual(DriveMoment.mergeSide(before: 5, after: 355), .right)    // across north
        XCTAssertEqual(DriveMoment.mergeSide(before: 355, after: 5), .left)
    }

    /// Routes the engine wrote (not names typed in a test): every turn, exit, merge, ramp, fork and roundabout is a moment.
    func testManeuversOnRecordedRoutesAreMoments() throws {
        var exits = 0
        for name in ["chapelhill-greensboro", "durham-raleigh", "raleigh-cary", "lb091-nc147-exit3", "lb091-nc147-exit4a"] {
            let r = try recordedRoute(name), moments = DriveMoment.all(maneuvers: r.maneuvers, warnings: RoadWarnings.all(route: r, vehicle: nil, cameras: true))
            let coached = Set(moments.compactMap(\.step)), hard = ["turn", "u_turn", "roundabout", "off_ramp", "on_ramp", "merge", "fork"]
            var at = 0.0
            for (i, m) in r.maneuvers.enumerated() {
                if i > 0, hard.contains(m.type), m.modifier != "straight" { XCTAssertTrue(coached.contains(i), "\(name) \(i): \(m.type) \(m.instruction)") }
                if let d = moments.first(where: { $0.step == i }) { XCTAssertEqual(d.at_m, at, accuracy: 0.5) }
                at += m.distance_m
            }
            let here = r.maneuvers.filter { $0.type == "off_ramp" }.count
            exits += here
            XCTAssertEqual(moments.filter { $0.kind == .exit }.count, here, name)
            let steps = r.maneuvers.map { CoachSummary.Step(type: $0.type, modifier: $0.modifier, at_m: 0, inNYC: false) }
            XCTAssertEqual(CoachSummary.items(steps: steps, warnings: []).first { $0.topic == .exit }?.count ?? 0, here, name)
            XCTAssertEqual(moments.map(\.at_m), moments.map(\.at_m).sorted())
        }
        XCTAssertGreaterThan(exits, 3)
    }
}
