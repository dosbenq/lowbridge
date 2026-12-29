import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class SetOffTests: XCTestCase {
    private static func durham() throws -> Engine {
        let file = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression/durham.graph")
        return try Engine(graphPath: file.path)
    }

    private func drive(_ fixes: [(course: Double, speed: Double, offset: Double, traveled: Double)], route: Double = 90) -> [SetOff] {
        var s = SetOff()
        return fixes.map { s.update(course_deg: $0.course, speed_mps: $0.speed, route_deg: route, offset_m: $0.offset, traveled_m: $0.traveled); return s }
    }

    func testStandingStillItIsNotKnown() {
        let out = drive([(-1, 0, 5, 0), (90, 0.4, 5, 0), (270, 1.5, 5, 3)])
        XCTAssertEqual(out.map(\.state), [.unknown, .unknown, .unknown])
        XCTAssertTrue(out.allSatisfy(\.asks))
    }

    func testTwoMovingFixesAlongTheRouteSettleIt() {
        let out = drive([(95, 4, 5, 2), (88, 5, 5, 7), (270, 9, 5, 2)])
        XCTAssertFalse(out[0].asks, "the card goes with the first fix along the route")
        XCTAssertEqual(out[0].state, .unknown, "the dot stays until the second")
        XCTAssertEqual(out[1].state, .known)
        XCTAssertEqual(out[2].state, .known, "once known it stays so")
    }

    func testDrivingTheOtherWaySaysSoUntilTheCarGoesAlong() {
        let out = drive([(270, 4, 5, 0), (268, 5, 8, 0), (92, 5, 5, 0), (90, 5, 5, 4)])
        XCTAssertEqual(out.map(\.state), [.unknown, .otherWay, .otherWay, .known])
        XCTAssertEqual(out.map(\.asks), [true, true, false, false])
    }

    func testTurningOutOfADrivewayOrMovingInACarParkSaysNothing() {
        XCTAssertEqual(drive([(180, 3, 5, 0), (170, 3, 5, 0), (0, 3, 5, 0)]).last?.state, .unknown)
        XCTAssertEqual(drive([(90, 3, 60, 0), (90, 3, 60, 0), (270, 3, 60, 0), (270, 3, 60, 0)]).last?.state, .unknown)
    }

    func testAOneFixSwingIsNotBelieved() {
        XCTAssertEqual(drive([(270, 3, 5, 0), (0, 0, 5, 0), (270, 3, 5, 0)]).last?.state, .unknown)
    }

    func testACrawlWithNoCourseSettlesByDistanceAlongTheRoute() {
        XCTAssertEqual(drive([(-1, 1, 5, 100), (-1, 1, 5, 140)]).last?.state, .unknown)
        XCTAssertEqual(drive([(-1, 1, 5, 100), (-1, 1, 5, 165)]).last?.state, .known)
        XCTAssertEqual(drive([(-1, 1, 5, 0), (-1, 1, 80, 165)]).last?.state, .unknown, "far from the line")
    }

    func testANewRouteCountsDistanceAfresh() {
        var s = SetOff()
        s.update(course_deg: -1, speed_mps: 0, route_deg: 90, offset_m: 5, traveled_m: 500)
        s.newRoute()
        s.update(course_deg: -1, speed_mps: 0, route_deg: 90, offset_m: 5, traveled_m: 0)
        s.update(course_deg: -1, speed_mps: 0, route_deg: 90, offset_m: 5, traveled_m: 30)
        XCTAssertEqual(s.state, .unknown)
    }

    /// "The route will update": a car that sets off the other way is seen as off the route within a few fixes.
    func testSettingOffTheOtherWayReroutes() throws {
        let engine = try Self.durham()
        let r = try XCTUnwrap(engine.route(RouteRequest(origin: Coordinate(lat: 35.9945, lon: -78.9065), destination: Coordinate(lat: 35.974, lon: -78.899))).route)
        let line = r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        let next = try XCTUnwrap(line.first { RouteTracker.meters(line[0], $0) > 1 })  // the line can begin with a doubled point
        let back = (RouteTracker.bearing(line[0], next) + 180).truncatingRemainder(dividingBy: 360)
        var tracker = MatchedRouteTracker(route: r, line: line, matcher: engine.makeMatcher()), off = OffRouteDetector(), set = SetOff()
        var rerouteAt: Int?
        for k in 0..<12 where rerouteAt == nil {
            let at = RouteSimulator.move(line[0], bearing: back, meters: Double(k) * 5)
            let m = try XCTUnwrap(tracker.update(GPSFix(lat: at.latitude, lon: at.longitude, course_deg: back, speed_mps: 5, time_s: Double(k)), accuracy_m: 5))
            set.update(course_deg: back, speed_mps: 5, route_deg: m.progress.bearing, offset_m: m.progress.offset_m, traveled_m: r.distance_m - m.progress.remaining_m)
            if off.record(offset_m: m.offRouteOffset_m, at: at, speed_mps: 5, accuracy_m: 5) { rerouteAt = k }
        }
        XCTAssertEqual(set.state, .otherWay)
        XCTAssertLessThanOrEqual(try XCTUnwrap(rerouteAt), 6)
    }

    /// The voice names the same street as the card, once, in place of "Head west".
    func testTheFirstWordsSpokenAreTheCards() throws {
        let engine = try Self.durham()
        let r = try XCTUnwrap(engine.route(RouteRequest(origin: Coordinate(lat: 35.9945, lon: -78.9065), destination: Coordinate(lat: 35.974, lon: -78.899))).route)
        var prompter = VoicePrompter()
        let at = GeoPoint(latitude: r.maneuvers[0].location.lat, longitude: r.maneuvers[0].location.lon)
        let said = prompter.guide(route: 1, maneuvers: r.maneuvers, step: 1, toStep_m: r.maneuvers[0].distance_m, speed_mps: 0, at: at, arrivalSide: nil, start: "Start toward Ninth Street")
        XCTAssertTrue(try XCTUnwrap(said).text.hasPrefix("Start toward Ninth Street"), said?.text ?? "")
    }

    func testTheWords() {
        func words(_ s: SetOffStreets?, offRoad: Bool = false, state: SetOff.State = .unknown) -> SetOffWords { .of(s, route_deg: 44, offRoad: offRoad, state: state) }
        let both = SetOffStreets(road: "Oak Street", ahead: "Ninth Street", behind: "Broad Street")
        XCTAssertEqual(words(both), SetOffWords(title: "Start toward Ninth Street", detail: "Broad Street should be behind you", spoken: "Start on Oak Street toward Ninth Street"))
        XCTAssertEqual(words(SetOffStreets(road: "Oak Street", ahead: "Ninth Street", oneWay: true)).detail, "Oak Street is one way: go with the traffic")
        XCTAssertEqual(words(both, offRoad: true), SetOffWords(title: "First get to Oak Street", detail: "Then drive toward Ninth Street",
                                                              spoken: "Get to Oak Street, then drive toward Ninth Street"))
        XCTAssertEqual(words(SetOffStreets(road: "Oak Street", oneWay: true)), SetOffWords(title: "Go the way traffic goes", detail: "Oak Street is one way"))
        XCTAssertEqual(words(SetOffStreets(road: "Oak Street")).title, "Head northeast on Oak Street")
        XCTAssertEqual(words(nil), SetOffWords(title: "Head northeast", detail: "Go the other way and the route updates"))
        XCTAssertEqual(words(nil, offRoad: true).title, "First get to the blue line")
        XCTAssertEqual(words(both, state: .otherWay).title, "You are heading the other way")
    }

    /// On the Durham test graph: routes from many places name a street to drive toward, never the road being driven, and the
    /// words are the same for the same fix.
    func testStreetsOnRealRoads() throws {
        let engine = try Self.durham()
        var routes = 0, ahead = 0, behind = 0, off = 0
        for k in 0..<200 {
            let o = Coordinate(lat: 35.96 + Double(k % 20) * 0.004, lon: -78.95 + Double(k / 20) * 0.009)
            let r = engine.route(RouteRequest(origin: o, destination: Coordinate(lat: 35.9945, lon: -78.9065)))
            guard let route = r.route, let edges = route.edge_ids, route.distance_m > 500 else { continue }
            routes += 1
            let at = GeoPoint(latitude: route.geometry.coordinates[0][1], longitude: route.geometry.coordinates[0][0])
            guard let s = SetOffStreets.of(graph: engine.graph, edges: edges, startOffset_m: route.start_offset_m ?? 0, traveled_m: 0, at: at) else { off += 1; continue }
            if let a = s.ahead { ahead += 1; XCTAssertNotEqual(a, s.road); XCTAssertNotEqual(a, s.behind) }
            if let b = s.behind { behind += 1; XCTAssertNotEqual(b, s.road) }
        }
        XCTAssertGreaterThan(routes, 100)
        XCTAssertEqual(off, 0)
        XCTAssertGreaterThan(ahead, routes / 2)
        XCTAssertNil(SetOffStreets.of(graph: engine.graph, edges: [engine.graph.edgeCount], startOffset_m: 0, traveled_m: 0, at: GeoPoint(latitude: 36, longitude: -78.9)))
        XCTAssertNil(SetOffStreets.of(graph: engine.graph, edges: [0], startOffset_m: 0, traveled_m: 0, at: GeoPoint(latitude: 0, longitude: 0)), "not this graph's edge")
    }
}
