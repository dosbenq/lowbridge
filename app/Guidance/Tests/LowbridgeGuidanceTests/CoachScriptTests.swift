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

    /// The app never tells a driver that it is safe, clear or their turn to go: only what to do with the car and where to look.
    func testNoLineOrCardSaysItIsSafeToGo() {
        var lines = Set([CoachScript.firstLight, CoachScript.missed] + [-3, -1, 1, 2].map(CoachScript.laneMove))
        func add(_ c: CoachCard?) {
            switch c { case .act(_, let t, let n), .notice(_, let t, let n): lines.formUnion([t, n]); case .checks(let cs, _): lines.formUnion(cs.map(\.label)); case nil: break }
        }
        for m in all {
            let s = CoachScript(m)
            lines.formUnion([s.ready?.line, s.standing?.line, s.order].compactMap { $0 } + s.look.map(\.words))
            add(s.ready?.card); add(s.standing?.card); add(.checks(s.look, s.picture))
        }
        XCTAssertGreaterThan(lines.count, 60)
        for l in lines {
            for bad in ["safe", "clear", "you can go", "go now", "go ahead", "your turn", "all good"] { XCTAssertFalse(l.lowercased().contains(bad), l) }
            XCTAssertLessThanOrEqual(l.split(separator: " ").count, 16, l)  // 6 seconds of speech; only the lines for a standing car come near it
        }
    }

    func testLinesSaidWhileMovingAreShortAndEveryCheckHasFewWords() {
        for m in all {
            let s = CoachScript(m)
            XCTAssertLessThanOrEqual((s.look.map(\.words).joined(separator: " ")).split(separator: " ").count, 9)
            XCTAssertLessThanOrEqual((s.ready?.line ?? "").split(separator: " ").count, 10, s.ready?.line ?? "")
            for c in s.look { XCTAssertLessThanOrEqual(c.label.split(separator: " ").count, 5, c.label) }
            XCTAssertLessThanOrEqual(s.look.count, 2)  // two checks: what fits in five seconds
            if !s.look.isEmpty, s.look.count > 1 { XCTAssertEqual(s.picture.steps, 2, "\(s.picture)") }
        }
        XCTAssertEqual(CoachPicture.stopLook.steps, CoachScript.stopLook.count)
    }

    func testTheWordsOfTheApprovedScript() {
        func ready(_ m: DriveMoment) -> String? { CoachScript(m).ready?.line }
        func look(_ m: DriveMoment) -> String { CoachScript(m).look.map(\.words).joined(separator: " ") }
        XCTAssertEqual(ready(moment(.turn, .right, .light)), "Turn right at the light. Signal, and slow down.")
        XCTAssertEqual(look(moment(.turn, .right, .light)), "People first. Then cars from the left.")
        XCTAssertEqual(CoachScript(moment(.turn, .right, .light)).standing?.line, "If it's red, look for a No Turn on Red sign. Not sure? Wait for green.")
        XCTAssertEqual(look(moment(.turn, .left, .light)), "Oncoming cars first. Then people.")
        XCTAssertEqual(CoachScript(moment(.turn, .left, .light)).standing?.line, "On a plain green light, oncoming cars still go first.")
        XCTAssertNil(CoachScript(moment(.turn, .right)).standing)
        XCTAssertEqual(ready(moment(.stop, .both, .allWay)), "All-way stop ahead. Slow down.")
        XCTAssertEqual(look(moment(.stop, .both, .allWay)), "Stop fully. First to stop goes first.")
        XCTAssertEqual(CoachScript(moment(.stop, .both, .allWay)).standing?.line, "Look left. Right. And left again.")
        XCTAssertEqual(look(moment(.turn, .left, .stop)), "Stop fully. Look left, right, and left again.")  // the sign's order, whichever way the car goes on
        XCTAssertEqual(ready(moment(.exit, .right)), "Your exit is next. Signal right.")
        var exit = moment(.exit, .right); exit.exitNumber = "33A-B"  // the number is what the signs show
        XCTAssertEqual(ready(exit), "Exit 33 A through B is next. Signal right.")
        XCTAssertEqual(CoachScript(exit).ready?.card, .act(.signalRight, title: "Signal right", note: "Exit 33A-B is next"))
        XCTAssertEqual(look(moment(.exit, .right)), "Mirror. Then over your shoulder.")
        XCTAssertEqual(ready(moment(.merge)), "Merging soon. Signal, and match their speed.")
        XCTAssertEqual(look(moment(.rail)), "Look both ways. Never stop on the tracks.")
        XCTAssertEqual(CoachScript.laneMove(1), "Move one lane right."); XCTAssertEqual(CoachScript.laneMove(-2), "Move two lanes left.")
        XCTAssertNil(CoachScript(moment(.bump)).ready?.line)  // a sound and a picture only
    }

    func testVariants() {
        var m = moment(.turn, .left, .light); m.endOfRoad = true
        XCTAssertEqual(CoachScript(m).look.map(\.words), ["Cars both ways.", "Then people."])  // at a T nobody is oncoming
        XCTAssertNil(CoachScript(m).standing)
        m = moment(.turn, .right, .light); m.inNYC = true
        XCTAssertEqual(CoachScript(m).standing?.line, "New York City has no right on red. Wait for green.")
        m = moment(.turn, .right); m.slight = true
        XCTAssertEqual(CoachScript(m).ready?.line, "Bear right. Signal, and slow down.")
        m = moment(.roundabout); m.roundaboutExit = 2
        XCTAssertEqual(CoachScript(m).ready?.line, "Roundabout. Slow down. Take the second exit.")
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
        XCTAssertEqual(fromLeft.ready?.line, "Merging soon. Signal right, and match their speed.")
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
