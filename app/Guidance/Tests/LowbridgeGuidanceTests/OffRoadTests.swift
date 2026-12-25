import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// The car where no road of the graph is (a car park, a complex's private drives): on a drive the marker stayed on the route
/// while the car moved, and rerouting asked again and again.
final class OffRoadTests: XCTestCase {
    let helper = RouteTrackerTests.helper()

    func update(_ t: inout MatchedRouteTracker, _ p: GeoPoint, _ time: Double, course: Double = 0, speed: Double = 4) throws -> MatchedProgress {
        try XCTUnwrap(t.update(GPSFix(lat: p.latitude, lon: p.longitude, course_deg: course, speed_mps: speed, time_s: time), accuracy_m: 8))
    }

    func testBesideTheRouteTheCarIsShownWhereItIs() throws {
        let base = try helper.makeTracker()
        var t = MatchedRouteTracker(route: base.route, line: base.line, matcher: nil)
        var shown: [GeoPoint] = []
        for k in 0..<5 {
            let fix = helper.fix(2 + Double(k) * 0.1, east_m: 60)
            let m = try update(&t, fix, Double(k))
            XCTAssertEqual(m.progress.shownPoint, fix)
            XCTAssertEqual(m.progress.snappedPoint.longitude, RouteTrackerTests.lon, accuracy: 1e-9)  // progress stays on the route
            shown.append(m.progress.shownPoint)
        }
        XCTAssertEqual(Set(shown.map(\.latitude)).count, 5)
    }

    /// Before the route's first point every fix snaps to that point: the marker must still move.
    func testBeforeTheStartOfTheRouteTheMarkerMoves() throws {
        let base = try helper.makeTracker()
        var t = MatchedRouteTracker(route: base.route, line: base.line, matcher: nil)
        var last = -90.0
        for (k, north) in [-1.2, -1.0, -0.8, -0.6].enumerated() {
            let m = try update(&t, helper.fix(north), Double(k))
            XCTAssertEqual(m.progress.snappedPoint, base.line[0])
            XCTAssertGreaterThan(m.progress.shownPoint.latitude, last)
            last = m.progress.shownPoint.latitude
        }
    }

    func testOnTheRouteTheCarIsSnappedAndNoiseDoesNotFlipIt() throws {
        let base = try helper.makeTracker()
        var t = MatchedRouteTracker(route: base.route, line: base.line, matcher: nil)
        var time = 0.0
        func away(_ east: Double) throws -> Bool {
            time += 1
            return try update(&t, helper.fix(1 + time * 0.1, east_m: east), time).progress.awayPoint != nil
        }
        XCTAssertFalse(try away(5))
        XCTAssertFalse(try away(22))  // inside the 25 m a good fix is trusted to
        XCTAssertTrue(try away(30))
        XCTAssertTrue(try away(22))   // back in only well inside
        XCTAssertFalse(try away(10))
    }

    func testAPoorFixIsTrustedFurther() {
        XCTAssertEqual(MatchedRouteTracker.trust_m(accuracy_m: -1), 25)
        XCTAssertEqual(MatchedRouteTracker.trust_m(accuracy_m: 8), 25)
        XCTAssertEqual(MatchedRouteTracker.trust_m(accuracy_m: 24), 36)
        XCTAssertEqual(MatchedRouteTracker.trust_m(accuracy_m: 65), 45)
    }

    func testRerouteGate() {
        XCTAssertFalse(RerouteGate.allows(roadNearby: false, offset_m: 70, speed_mps: 4))   // a car park
        XCTAssertFalse(RerouteGate.allows(roadNearby: false, offset_m: 70, speed_mps: nil))
        XCTAssertTrue(RerouteGate.allows(roadNearby: true, offset_m: 70, speed_mps: 4))     // another road
        XCTAssertTrue(RerouteGate.allows(roadNearby: false, offset_m: 70, speed_mps: 11))   // a street a long trip's graph left out
        XCTAssertTrue(RerouteGate.allows(roadNearby: false, offset_m: 250, speed_mps: 4))
    }

    /// The matcher takes a road up to 60 m from the fix. The route's own road that far away used to count as "on the route":
    /// the marker sat on it and nothing rerouted.
    func testARoadFarFromTheFixIsNotTheOneTheCarIsOn() throws {
        let engine = try Engine(graphPath: MatchDrivesTests.durhamGraph.path)
        let finder = engine.makeMatcher()
        // a fix 40 to 55 m from a road with no road within 30 m of it, and a route along that road
        var found: (route: Route, road: RoadMatch, fix: GeoPoint)?
        let g = engine.graph
        for e in stride(from: 0, to: g.edgeCount, by: 37) where found == nil && g.lengthM(e) > 300 {
            let s = g.shape(e), a = s[0], b = s[s.count - 1]
            let mid = finder.locate(edge: e, frac: 0.5)
            let side = (mid.bearing_deg + 90) * .pi / 180
            let fix = GeoPoint(latitude: mid.lat + 48 * cos(side) / 110_574, longitude: mid.lon + 48 * sin(side) / (111_320 * cos(mid.lat * .pi / 180)))
            guard finder.roads(near: fix.latitude, fix.longitude, radius_m: 30).isEmpty else { continue }
            let resp = engine.route(RouteRequest(origin: Coordinate(lat: a.lat, lon: a.lon), destination: Coordinate(lat: b.lat, lon: b.lon)))
            guard let r = resp.route, r.distance_m < 1.2 * g.lengthM(e) else { continue }
            found = (r, mid, fix)
        }
        let f = try XCTUnwrap(found, "no lonely road on the Durham graph")
        var t = MatchedRouteTracker(route: f.route, line: f.route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) },
                                    matcher: engine.makeMatcher())
        let m = try XCTUnwrap(t.update(GPSFix(lat: f.fix.latitude, lon: f.fix.longitude, course_deg: f.road.bearing_deg, speed_mps: 4, time_s: 0), accuracy_m: 8))
        XCTAssertNotNil(m.road, "the matcher still finds the road")
        XCTAssertNotEqual(m.onRoute, true)
        XCTAssertGreaterThan(m.offRouteOffset_m, 40)
        XCTAssertFalse(m.roadNearby)
        XCTAssertEqual(m.progress.shownPoint, f.fix)
    }
}
