import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-092: the in-app route simulator drives the planned route; its fixes go through the same per-fix loop as the recorded
/// durham-drive GPX (DriveReplayTests.drive) and must give the same maneuver sequence and the same reroute on the missed turn.
final class RouteSimulatorTests: XCTestCase {
    let replay = DriveReplayTests.helper()

    func fixture(_ name: String) throws -> (routes: [Route], gpx: [GeoPoint], expected: [String]) {
        let fx = try JSONSerialization.jsonObject(with: Data(contentsOf: DriveReplayTests.dir.appendingPathComponent(name))) as! [String: Any]
        let routes = try (fx["routes"] as! [Any]).map { try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: $0)) }
        let gpx = try String(contentsOf: URL(fileURLWithPath: fx["gpx"] as! String, relativeTo: DriveReplayTests.dir), encoding: .utf8)
        let pts = try NSRegularExpression(pattern: #"lat="([\d.-]+)" lon="([\d.-]+)""#).matches(in: gpx, range: NSRange(gpx.startIndex..., in: gpx))
            .map { m in GeoPoint(latitude: Double(gpx[Range(m.range(at: 1), in: gpx)!])!, longitude: Double(gpx[Range(m.range(at: 2), in: gpx)!])!) }
        return (routes, pts, fx["expected"] as! [String])
    }

    func line(_ r: Route) -> [GeoPoint] { r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) } }

    /// What must match between two drives: the step changes, the reroute and the arrival (not fix numbers or the prompt wording).
    func shape(_ events: [String]) -> [String] {
        events.filter { !$0.contains(" say: ") }.map { e in
            var s = String(e.drop { $0 != " " }.dropFirst())
            if let r = s.range(of: #" \(\d+ m\)"#, options: .regularExpression) { s.removeSubrange(r) }
            return s
        }
    }

    /// The whole drive, to the stop (no tracker): every fix the simulator emits.
    func fullDrive(_ r: Route, noise: SimulatorNoise = .none) -> [SimulatedFix] {
        var sim = RouteSimulator(route: r, line: line(r), noise: noise)
        var out: [SimulatedFix] = []
        while let f = sim.step() { out.append(f) }
        return out
    }

    func simulate(_ routes: [Route], noise: SimulatorNoise = .none, miss: Int? = nil) throws -> (events: [String], fixes: [SimulatedFix]) {
        var sim = RouteSimulator(route: routes[0], line: line(routes[0]), noise: noise)
        if let m = miss { sim.miss(maneuver: m) }
        var fixes: [SimulatedFix] = []
        let events = try replay.drive(routes: routes, fix: { _ in
            guard let f = sim.step() else { return nil }
            fixes.append(f); return f.point
        }, rerouted: { sim.attach(route: $0, line: self.line($0)) })
        return (events, fixes)
    }

    func testMissedTurnMatchesTheRecordedGPXDrive() throws {
        let fx = try fixture("1-missed-turn.json")
        let gpx = try replay.run(routes: fx.routes, fixes: fx.gpx)
        XCTAssertEqual(gpx, fx.expected)
        let sim = try simulate(fx.routes, miss: 6)  // the GPX misses "Turn right onto South Gregson Street", maneuver 6 of the first route
        XCTAssertEqual(shape(sim.events), shape(gpx), "simulated:\n\(sim.events.joined(separator: "\n"))")
        XCTAssertTrue(sim.events.contains { $0.contains("route 2 of 2 loaded") })
        XCTAssertEqual(sim.events.filter { $0.contains("off route") }.count, 1)
        XCTAssertTrue(sim.events.contains { $0.contains("route 2 of 2 loaded") })
        XCTAssertTrue(sim.events.last!.hasSuffix(" arrived"))
        // The same prompts are spoken, in the same order.
        func said(_ e: [String]) -> [String] {  // lanes are said within 805 m: a first prompt near that mark may or may not have them
            e.filter { $0.contains(" say: ") }.map { String($0.drop { $0 != " " })
                .replacingOccurrences(of: #"[Uu]se the .*?lanes? to "#, with: "", options: .regularExpression).lowercased() }
        }
        // The same maneuvers are told, in the same order. How far out each prompt falls (and so whether it says a distance, or a
        // farther one is skipped because the next would cut it off) hangs on where the first fix after a turn lands.
        func told(_ e: [String]) -> [String] {
            said(e).map { $0.replacingOccurrences(of: #"^ say: in [^,]*, "#, with: " say: ", options: .regularExpression) }
                .reduce(into: []) { if !($0.last?.hasPrefix($1) ?? false) { $0.append($1) } }  // "turn right" just after the full sentence is the same turn
        }
        XCTAssertEqual(told(sim.events), told(gpx))
    }

    func testCleanDrivesAnnounceEveryManeuverTheRecordedGPXDriveReached() throws {
        for name in ["2-clean-25ms.json", "3-truck-gps-outlier.json"] {
            let fx = try fixture(name)
            let gpx = shape(try replay.run(routes: fx.routes, fixes: fx.gpx))
            let sim = shape(try simulate(fx.routes).events)
            XCTAssertFalse(sim.contains { $0.contains("off route") }, name)
            // The simulated car reports every maneuver in order; the 25 m/s GPX fixes are 25 m apart and skip a short one.
            let all = fx.routes[0].maneuvers.indices.dropFirst().map { "step \($0): " + fx.routes[0].maneuvers[$0].instruction } + ["arrived"]
            XCTAssertEqual(sim, all, name)
            var rest = sim[...]
            for e in gpx { guard let i = rest.firstIndex(of: e) else { return XCTFail("\(name): \(e) is not in the simulated drive") }; rest = rest[(i + 1)...] }
        }
    }

    func testNoisyDriveStillFollowsTheRouteAndIsDeterministic() throws {
        let fx = try fixture("1-missed-turn.json")
        let a = try simulate(fx.routes, noise: .gps), b = try simulate(fx.routes, noise: .gps)
        XCTAssertEqual(a.fixes, b.fixes)
        XCTAssertEqual(a.events, b.events)
        XCTAssertFalse(a.events.contains { $0.contains("off route") })
        XCTAssertEqual(a.fixes.first?.accuracy_m, 8)
        let clean = try simulate(fx.routes).fixes
        XCTAssertNotEqual(a.fixes[10].point, clean[10].point)
        var other = SimulatorNoise.gps; other.seed = 7
        XCTAssertNotEqual(try simulate(fx.routes, noise: other).fixes[10].point, a.fixes[10].point)
    }

    func testFixesAreOneHertzAtRoadSpeedsWithTheRoadsHeading() throws {
        let r = try fixture("2-clean-25ms.json").routes[0]
        let l = line(r), tracker0 = RouteTracker(route: r, line: l)
        let fixes = fullDrive(r)
        var tracker = tracker0
        XCTAssertGreaterThan(fixes.count, 60)
        for (i, f) in fixes.enumerated() {
            XCTAssertEqual(f.t, Double(i + 1), accuracy: 1e-9)  // one fix a second on the simulated clock
            XCTAssertLessThanOrEqual(f.speed_mps, 38.1)
            let p = tracker.update(f.point)!
            XCTAssertLessThan(p.offset_m, 0.5)  // on the line
            if f.speed_mps > 3, i > 0, i < fixes.count - 1 {
                let moved = RouteTracker.meters(fixes[i - 1].point, f.point)
                XCTAssertEqual(moved, f.speed_mps, accuracy: 3.5, "fix \(i): distance covered in a second is about the speed")
            }
            XCTAssertTrue((0..<360).contains(f.course_deg))
        }
        XCTAssertEqual(fixes.first!.speed_mps, 2, accuracy: 0.01)  // pulls away from rest
        XCTAssertEqual(fixes.last!.speed_mps, 0)
        // Heading: the road's bearing at the car, except within a few metres of a corner where the car is turning.
        tracker = tracker0
        var close = 0
        for f in fixes {
            let p = tracker.update(f.point)!
            if abs((f.course_deg - p.bearing + 540).truncatingRemainder(dividingBy: 360) - 180) < 12 { close += 1 }
        }
        XCTAssertGreaterThan(Double(close) / Double(fixes.count), 0.9)
    }

    func testBrakesForTurnsAndStopsAtTheArrival() throws {
        let fx = try fixture("1-missed-turn.json")
        let r = fx.routes[0], l = line(r)
        let fixes = fullDrive(r)
        var tracker = RouteTracker(route: r, line: l)
        var slowest = [Int: Double]()
        for f in fixes {
            let p = tracker.update(f.point)!
            if p.toStep_m < 15 { slowest[p.step] = min(slowest[p.step] ?? 99, f.speed_mps) }
        }
        for (i, m) in r.maneuvers.enumerated() where i > 0 && i < r.maneuvers.count - 1 && RouteSimulator.isTurn(m) {
            XCTAssertLessThan(slowest[i] ?? 99, 12.5, "maneuver \(i) is taken slowly")
        }
        XCTAssertEqual(fixes.last!.speed_mps, 0)
        XCTAssertLessThan(RouteTracker.meters(fixes.last!.point, l.last!), 1)
    }

    func testSkipToTheNextManeuverStaysOnRouteInSteps() throws {
        let fx = try fixture("1-missed-turn.json")
        let r = fx.routes[0], l = line(r)
        var sim = RouteSimulator(route: r, line: l)
        var tracker = RouteTracker(route: r, line: l), off = OffRouteDetector()
        for _ in 0..<5 { _ = tracker.update(sim.step()!.point) }  // under way
        var seen = [Int]()
        for _ in 0..<r.maneuvers.count {
            let before = sim.upcoming
            let burst = sim.skipToNextManeuver()
            XCTAssertFalse(burst.isEmpty)
            for f in burst {
                let p = tracker.update(f.point)!
                XCTAssertLessThan(p.offset_m, 1)
                XCTAssertFalse(off.record(offset_m: p.offset_m))
            }
            XCTAssertGreaterThanOrEqual(sim.upcoming, before)
            seen.append(sim.upcoming)
            for _ in 0..<3 { if let f = sim.step() { _ = tracker.update(f.point) } }
            if sim.finished { break }
        }
        XCTAssertTrue(seen.contains(3), "skipped over the 806 m merge leg without a jump the tracker could not follow: \(seen)")
        XCTAssertEqual(seen, seen.sorted(), "never goes back")
    }

    func testMissNextTurnGoesStraightAndAttachRejoins() throws {
        let fx = try fixture("1-missed-turn.json")
        var sim = RouteSimulator(route: fx.routes[0], line: line(fx.routes[0]))
        for _ in 0..<3 { _ = sim.step() }
        XCTAssertTrue(sim.missNextTurn())
        var last: SimulatedFix?
        var tracker = RouteTracker(route: fx.routes[0], line: line(fx.routes[0]))
        var maxOff = 0.0
        for _ in 0..<40 {
            let f = sim.step()!; last = f
            maxOff = max(maxOff, tracker.update(f.point)!.offset_m)
            if sim.offRoute { XCTAssertGreaterThanOrEqual(f.speed_mps, 2) }
        }
        XCTAssertTrue(sim.offRoute)
        XCTAssertGreaterThan(maxOff, 40)
        XCTAssertGreaterThanOrEqual(last!.speed_mps, 2)
        sim.attach(route: fx.routes[1], line: line(fx.routes[1]))
        XCTAssertFalse(sim.offRoute)
        XCTAssertEqual(sim.upcoming, 1)
    }

    func testReplaysRecordedMotionLogFixes() {
        var log = MotionLog.Contents(header: .init(started: Date(timeIntervalSince1970: 0), motionHz: 50, positions: true))
        log.locations = [.init(t: 1, latitude: 36, longitude: -78.9, accuracy: 6, speed: 12, course: 90),
                         .init(t: 2, latitude: nil, longitude: nil, accuracy: 6, speed: 12),
                         .init(t: 3, latitude: 36.0001, longitude: -78.899, accuracy: 7, speed: 13, course: 91)]
        let f = RecordedFixes.fixes(log)
        XCTAssertEqual(f.map(\.t), [1, 3])
        XCTAssertEqual(f[1].accuracy_m, 7)
        XCTAssertEqual(f[0].course_deg, 90)
    }
}
