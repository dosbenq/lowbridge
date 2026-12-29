import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// Turns the driver takes all the time: which they are, on the committed Durham graph, and what the voice says at them.
final class KnownRoadsTests: XCTestCase {
    private func durham() throws -> (Engine, Route) {
        let graph = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression/durham.graph")
        let engine = try Engine(graphPath: graph.path)
        let r = try XCTUnwrap(engine.route(RouteRequest(origin: Coordinate(lat: 36.031, lon: -78.91), destination: Coordinate(lat: 35.955, lon: -78.899))).route)
        return (engine, r)
    }

    /// The junctions a drive along `r` records, `times` times over.
    private func driven(_ r: Route, _ g: Graph, times: Int) -> DrivingHistory {
        var h = DrivingHistory()
        for _ in 0..<times {
            var rec = JunctionRecorder()
            for e in r.edge_ids ?? [] { for c in rec.observe(edge: e, graph: g) { h.record(c) } }
        }
        return h
    }

    func testTurnsAreKnownOnlyAfterEnoughDrivesTheSameWay() throws {
        let (engine, r) = try durham(), g = engine.graph
        let eligible = Set(r.maneuvers.indices.filter { KnownRoads.types.contains(r.maneuvers[$0].type) })
        XCTAssertGreaterThan(eligible.count, 2)
        XCTAssertEqual(KnownRoads.turns(r, graph: g, history: DrivingHistory()), [])
        XCTAssertEqual(KnownRoads.turns(r, graph: g, history: driven(r, g, times: 4)), [], "four drives are not enough")
        let known = KnownRoads.turns(r, graph: g, history: driven(r, g, times: 5))
        XCTAssertTrue(known.isSubset(of: eligible))
        XCTAssertGreaterThanOrEqual(known.count, eligible.count - 1, "nearly every turn of the route is at a junction that was recorded")
    }

    func testAJunctionUsuallyTakenAnotherWayIsNotKnown() throws {
        let (engine, r) = try durham(), g = engine.graph
        var h = driven(r, g, times: 5)
        let known = KnownRoads.turns(r, graph: g, history: h)
        // The same junctions, each now left some other way more often than along the route.
        let edges = try XCTUnwrap(r.edge_ids)
        for i in 0..<edges.count - 1 {
            for other in g.outEdges(g.target(edges[i])) where other != edges[i + 1] {
                guard let c = g.junctionChoice(from: edges[i], to: other) else { continue }
                for _ in 0..<10 { h.record(c) }
                break
            }
        }
        XCTAssertGreaterThan(known.count, 0)
        XCTAssertEqual(KnownRoads.turns(r, graph: g, history: h), [])
    }

    func testARouteOfAnotherGraphIsNotRead() throws {
        let (engine, r) = try durham()
        var bad = r
        bad.edge_ids = [engine.graph.edgeCount, engine.graph.edgeCount + 1]
        XCTAssertEqual(KnownRoads.turns(bad, graph: engine.graph, history: driven(r, engine.graph, times: 5)), [])
    }

    func testRecorderStartsOverOnAnotherGraph() throws {
        let (a, r) = try durham(), (b, _) = try durham()
        let edges = try XCTUnwrap(r.edge_ids)
        let i = try XCTUnwrap((0..<edges.count - 1).first { a.graph.junctionChoice(from: edges[$0], to: edges[$0 + 1]) != nil })
        var rec = JunctionRecorder()
        _ = rec.observe(edge: edges[i], graph: a.graph)
        XCTAssertEqual(rec.observe(edge: edges[i + 1], graph: b.graph), [], "an edge id of the old graph says nothing about the new one")
        _ = rec.observe(edge: edges[i], graph: b.graph)
        XCTAssertEqual(rec.observe(edge: edges[i + 1], graph: b.graph).count, 1)
    }

    // MARK: what is said

    private func man(_ type: String, _ text: String, dist: Double, duration: Double = 0) -> Maneuver {
        let j: [String: Any] = ["type": type, "location": ["lat": 0, "lon": 0], "geometry_index": 0, "bearing_before_deg": 0, "bearing_after_deg": 0, "distance_m": dist,
                                "duration_s": duration, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "", "instruction": text, "road": "", "distance_before_m": 0]
        return try! JSONDecoder().decode(Maneuver.self, from: JSONSerialization.data(withJSONObject: j))
    }

    /// Everything said on the way to maneuver 1, at `speed` m/s, from `from` metres out.
    private func said(_ ms: [Maneuver], known: Set<Int>, speed: Double, from: Double) -> [String] {
        var p = VoicePrompter(), out: [String] = []
        for d in stride(from: from, through: 0, by: -speed) {
            if let s = p.guide(route: 1, maneuvers: ms, step: 1, toStep_m: d, speed_mps: speed, at: nil, arrivalSide: nil, known: known) { out.append(s.text) }
        }
        return out
    }

    func testOneShortPromptOnACityStreet() {
        let ms = [man("depart", "Head north on A Street", dist: 1000, duration: 100), man("turn", "Turn left onto Main Street", dist: 900, duration: 90),
                  man("arrive", "Destination ahead", dist: 0)]
        let full = said(ms, known: [], speed: 10, from: 990)
        XCTAssertTrue(full.contains { $0.contains("Main Street") && $0.hasPrefix("In ") }, "\(full)")
        let short = said(ms, known: [1], speed: 10, from: 990)
        XCTAssertEqual(short.filter { !$0.hasPrefix("Head ") }, ["Turn left"], "\(short)")
    }

    func testFreewayExitKeepsTheHalfMile() {
        let ms = [man("merge", "Merge onto I-40 E", dist: 8000, duration: 280), man("off_ramp", "Take exit 279 toward Raleigh", dist: 500, duration: 30),
                  man("arrive", "Destination ahead", dist: 0)]
        let full = said(ms, known: [], speed: 29, from: 7990)
        XCTAssertTrue(full.contains { $0.hasPrefix("In 2 miles") }, "\(full)")
        XCTAssertEqual(said(ms, known: [1], speed: 29, from: 7990), ["In half a mile, take exit 279", "In a quarter mile, take exit 279"])
    }

    func testTheTurnRightAfterAKnownOne() {
        let ms = [man("depart", "Head north on A Street", dist: 1000, duration: 100), man("turn", "Turn left onto Main Street", dist: 80, duration: 8),
                  man("turn", "Turn right onto 2nd Avenue", dist: 900, duration: 90), man("arrive", "Destination ahead", dist: 0)]
        XCTAssertEqual(VoicePrompt.knownSentence(ms[1], next: ms[2], nextKnown: true, legSpeed: 10), "Turn left, then turn right")
        XCTAssertNil(VoicePrompt.knownSentence(ms[1], next: ms[2], nextKnown: false, legSpeed: 10), "a new turn right after it is told in full")
        XCTAssertEqual(said(ms, known: [1], speed: 10, from: 990), said(ms, known: [], speed: 10, from: 990))
    }

    func testShortWording() {
        func short(_ type: String, _ text: String) -> String? { VoicePrompt.knownSentence(man(type, text, dist: 900), next: nil, nextKnown: false, legSpeed: 10) }
        XCTAssertEqual(short("turn", "At the end of the road, turn left onto West Main Street"), "Turn left")
        XCTAssertEqual(short("turn", "Turn right to stay on Cole Mill Road"), "Turn right")
        XCTAssertEqual(short("fork", "Keep left at the fork to take exit 5 for I-40 toward Raleigh"), "Keep left at the fork")
        XCTAssertEqual(short("on_ramp", "Take the ramp on the right for I-40 toward Raleigh"), "Take the ramp on the right")
        XCTAssertEqual(short("off_ramp", "Take the exit toward Raleigh"), "Take the exit")
    }

    /// After a reroute, another turn a block away that is said in the same two words must still be said.
    func testTheSameShortWordsForAnotherTurnAreNotARepeat() {
        var p = VoicePrompter()
        let at = GeoPoint(latitude: 36, longitude: -78.9)
        XCTAssertNotNil(p.update(route: 1, step: 1, type: "turn", instruction: "Turn left", legSpeed: 10, toStep_m: 60, at: at, known: true, place: "Turn left onto Main Street"))
        XCTAssertNil(p.update(route: 2, step: 1, type: "turn", instruction: "Turn left", legSpeed: 10, toStep_m: 60, at: at, known: true, place: "Turn left onto Main Street"))
        XCTAssertNotNil(p.update(route: 3, step: 1, type: "turn", instruction: "Turn left", legSpeed: 10, toStep_m: 60, at: at, known: true, place: "Turn left onto Oak Street"))
    }

    func testCoachedDriversHearEverything() {
        var s = VoiceSettings()
        XCTAssertTrue(s.shortensKnownRoads)
        s.level = .beginner; XCTAssertFalse(s.shortensKnownRoads)
        s.level = .newToUS; XCTAssertFalse(s.shortensKnownRoads)
        s.level = .proficient; s.shortOnKnownRoads = false; XCTAssertFalse(s.shortensKnownRoads)
        let d = UserDefaults(suiteName: "known-roads-tests")!
        d.removePersistentDomain(forName: "known-roads-tests")
        XCTAssertTrue(VoiceSettings.load(d).shortOnKnownRoads)
        s.save(d); XCTAssertFalse(VoiceSettings.load(d).shortOnKnownRoads)
    }
}
