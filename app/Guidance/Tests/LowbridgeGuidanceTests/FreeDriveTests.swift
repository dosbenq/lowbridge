import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance
@testable import LowbridgeHorizon

/// LB-046: when free drive is on, and what it shows and says.
final class FreeDriveTests: XCTestCase {
    func testStartsWhenTheCarHoldsSpeedAndOnlyThen() {
        var t = FreeDriveTrigger()
        XCTAssertFalse(t.update(speed_mps: 12, now: 100, routeActive: false), "one fast fix is not driving yet")
        XCTAssertFalse(t.update(speed_mps: 12, now: 102, routeActive: false))
        XCTAssertTrue(t.update(speed_mps: 12, now: 104.5, routeActive: false))
        var slow = FreeDriveTrigger()  // walking, a bike, a car in a car park
        for i in 0..<60 { XCTAssertFalse(slow.update(speed_mps: 3, now: 100 + Double(i), routeActive: false)) }
        var gap = FreeDriveTrigger()  // fast, then slow: the count starts over
        gap.update(speed_mps: 12, now: 100, routeActive: false); gap.update(speed_mps: 2, now: 102, routeActive: false)
        XCTAssertFalse(gap.update(speed_mps: 12, now: 104, routeActive: false)); XCTAssertFalse(gap.update(speed_mps: 12, now: 107, routeActive: false))
        XCTAssertTrue(gap.update(speed_mps: 12, now: 108.5, routeActive: false))
    }

    func testUnknownSpeedIsNeitherMovingNorStopped() {
        var t = FreeDriveTrigger()
        for i in 0..<30 { XCTAssertFalse(t.update(speed_mps: -1, now: 100 + Double(i), routeActive: false)); XCTAssertFalse(t.update(speed_mps: nil, now: 100 + Double(i), routeActive: false)) }
        t.update(speed_mps: 15, now: 200, routeActive: false); t.update(speed_mps: -1, now: 203, routeActive: false)
        XCTAssertTrue(t.update(speed_mps: 15, now: 205, routeActive: false))
        for i in 0..<400 { t.update(speed_mps: -1, now: 205 + Double(i), routeActive: false) }
        XCTAssertFalse(t.active, "400 s without a known speed is 180 s of not moving")
    }

    func testARedLightDoesNotEndItButALongStopDoes() {
        var t = FreeDriveTrigger()
        t.update(speed_mps: 15, now: 0, routeActive: false); t.update(speed_mps: 15, now: 5, routeActive: false)
        XCTAssertTrue(t.active)
        for s in stride(from: 6.0, through: 120, by: 1) { XCTAssertTrue(t.update(speed_mps: 0, now: s, routeActive: false), "a light of two minutes") }
        t.update(speed_mps: 10, now: 125, routeActive: false)
        for s in stride(from: 126.0, to: 125 + 180, by: 5) { XCTAssertTrue(t.update(speed_mps: 0, now: s, routeActive: false)) }
        XCTAssertFalse(t.update(speed_mps: 0, now: 125 + 180, routeActive: false))
    }

    func testTheClockEndsItWhenFixesStop() {  // a parked iPhone may send no more fixes
        var t = FreeDriveTrigger()
        t.update(speed_mps: 15, now: 0, routeActive: false); t.update(speed_mps: 15, now: 5, routeActive: false)
        XCTAssertTrue(t.tick(now: 100))
        XCTAssertFalse(t.tick(now: 5 + 180))
    }

    func testAManualStartWhileParkedStaysOnForAWhile() {
        var t = FreeDriveTrigger()
        t.start(now: 1000)
        XCTAssertTrue(t.active); XCTAssertTrue(t.manual)
        for s in stride(from: 1001.0, to: 1170, by: 3) { XCTAssertTrue(t.update(speed_mps: 0, now: s, routeActive: false), "parked, not ended at once") }
        XCTAssertFalse(t.update(speed_mps: 0, now: 1181, routeActive: false))
    }

    func testEndingWhileMovingDoesNotRestartUntilTheCarHasStopped() {
        var t = FreeDriveTrigger()
        t.update(speed_mps: 15, now: 0, routeActive: false); t.update(speed_mps: 15, now: 5, routeActive: false)
        t.end()
        for s in stride(from: 6.0, to: 60, by: 1) { XCTAssertFalse(t.update(speed_mps: 15, now: s, routeActive: false), "the driver ended it") }
        t.update(speed_mps: 0, now: 60, routeActive: false)  // stopped once
        t.update(speed_mps: 15, now: 70, routeActive: false)
        XCTAssertTrue(t.update(speed_mps: 15, now: 75, routeActive: false))
    }

    func testARouteEndsItCleanlyAndFreeDriveCanFollowTheRoute() {
        var t = FreeDriveTrigger()
        t.update(speed_mps: 15, now: 0, routeActive: false); t.update(speed_mps: 15, now: 5, routeActive: false)
        XCTAssertFalse(t.update(speed_mps: 15, now: 6, routeActive: true))
        XCTAssertFalse(t.active); XCTAssertFalse(t.manual)
        for s in stride(from: 7.0, to: 60, by: 1) { XCTAssertFalse(t.update(speed_mps: 15, now: s, routeActive: true), "no free drive while a route is driven") }
        t.update(speed_mps: 15, now: 61, routeActive: false)  // the route ended while moving: free drive picks up again
        XCTAssertTrue(t.update(speed_mps: 15, now: 66, routeActive: false))
    }

    // MARK: what it shows

    private func state(_ configure: (inout AheadState) -> Void) -> AheadState { var s = AheadState(); configure(&s); return s }
    private func curve(advisory: Double, at d: Double = 200, belowLimit: Bool = true, key: String = "c1") -> CurveAhead {
        CurveAhead(direction: "left", radius_m: advisory * advisory / 2, advisory_mps: advisory, distance_m: d, length_m: 60, belowLimit: belowLimit, key: key)
    }

    func testCurvesAlertOnlyWhenTheCarIsFasterThanTheAdvisorySpeed() {
        let at20 = { (c: CurveAhead, v: Double) in FreeDriveAlerts.warnings(self.state { $0.curve = c }, speed_mps: v, vehicle: nil, cameras: false) }
        XCTAssertEqual(at20(curve(advisory: 12), 20).first?.kind, .curve)
        XCTAssertEqual(at20(curve(advisory: 12), 20).first?.emphasis, .tight, "12 is under 65% of 20: sharp")
        XCTAssertEqual(at20(curve(advisory: 16), 20).first?.emphasis, .normal)
        XCTAssertTrue(at20(curve(advisory: 19), 20).isEmpty, "close to the car's speed: nothing to say")
        XCTAssertEqual(at20(curve(advisory: 12), 14).first?.kind, .curve, "only a little over the advisory")
        XCTAssertTrue(at20(curve(advisory: 12), 8).isEmpty, "slower than the advisory")
        XCTAssertTrue(at20(curve(advisory: 12), 3).isEmpty, "crawling")
        XCTAssertTrue(at20(curve(advisory: 12, belowLimit: false), 20).isEmpty, "the limit is already lower than the advisory speed")
    }

    func testFeaturesLimitsAndCameras() {
        let loc = HorizonCoordinate(lat: 36, lon: -78.9)
        var s = AheadState()
        s.features = [FeatureAhead(type: "level_crossing", applies_to: "both", detail: "", distance_m: 120, location: loc),
                      FeatureAhead(type: "speed_camera", applies_to: "forward", detail: "", distance_m: 300, location: loc)]
        s.restriction = RestrictionAhead(type: "maxheight", unit: "m", value: 3.4, distance_m: 250, length_m: 10, blocks_vehicle: true, key: "maxheight@way1")
        var v = Vehicle(); v.height_m = 4
        let on = FreeDriveAlerts.warnings(s, speed_mps: 15, vehicle: v, cameras: true), off = FreeDriveAlerts.warnings(s, speed_mps: 15, vehicle: v, cameras: false)
        XCTAssertEqual(on.map(\.kind), [.railCrossing, .height, .speedCamera])
        XCTAssertEqual(off.map(\.kind), [.railCrossing, .height], "cameras filtered where they are not allowed or not wanted")
        XCTAssertEqual(on[1].emphasis, .exceeded); XCTAssertEqual(on[1].vehicleValue, 4)
        s.restriction?.blocks_vehicle = nil  // a car: the vehicle's size is not known, so a limit is not shown
        XCTAssertEqual(FreeDriveAlerts.warnings(s, speed_mps: 15, vehicle: nil, cameras: false).map(\.kind), [.railCrossing])
    }

    func testEachPlaceIsSpokenOnceAcrossFixes() {
        var a = RoadWarningAnnouncer()
        var said: [String] = []
        var d = 400.0
        while d > -20 {  // the car closes on a curve and a crossing at 15 m/s, one fix a second
            var s = AheadState()
            s.curve = curve(advisory: 9, at: max(d, 0), key: "curve@way7+3")
            s.features = d > 0 ? [FeatureAhead(type: "level_crossing", applies_to: "both", detail: "", distance_m: d + 100, location: HorizonCoordinate(lat: 36, lon: -78.9))] : []
            let sel = FreeDriveAlerts.selection(s, speed_mps: 15, vehicle: nil, cameras: false)
            if let p = a.update(sel, traveled_m: 0, toStep_m: .infinity, legSpeed: 0, speed_mps: 15, busy: false) { said.append(p.text) }
            d -= 15
        }
        XCTAssertEqual(said.count, 2, "\(said)")
        XCTAssertTrue(said.contains { $0.hasPrefix("Sharp curve left in") && $0.hasSuffix("slow to 20") }, "\(said)")
        XCTAssertTrue(said.contains { $0.hasPrefix("Railroad crossing") })
    }

    func testMutedAlertsAreConsumedButNotAudible() {
        var a = RoadWarningAnnouncer(); a.muted = true
        var s = AheadState(); s.curve = curve(advisory: 9, at: 150)
        let sel = FreeDriveAlerts.selection(s, speed_mps: 15, vehicle: nil, cameras: false)
        XCTAssertEqual(a.update(sel, traveled_m: 0, toStep_m: .infinity, legSpeed: 0, speed_mps: 15, busy: false)?.audible, false)
        XCTAssertNil(a.update(sel, traveled_m: 0, toStep_m: .infinity, legSpeed: 0, speed_mps: 15, busy: false))
    }

    /// A drive on the committed Durham graph with no route: matched like the app does, the horizon's main path feeds the chip.
    func testDriveOnTheDurhamGraphWithoutARoute() throws {
        let graph = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }.appendingPathComponent("tests/regression/durham.graph")
        let engine = try Engine(graphPath: graph.path)
        let r = try XCTUnwrap(engine.route(RouteRequest(origin: Coordinate(lat: 36.031, lon: -78.91), destination: Coordinate(lat: 35.955, lon: -78.899))).route)
        let pts = r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        let matcher = engine.makeMatcher(), ahead = AheadGuidance(graph: engine.graph)
        var trigger = FreeDriveTrigger(), announcer = RoadWarningAnnouncer()
        var at = 0.0, k = 0, chips = 0, limits = 0, kinds = Set<RoadWarning.Kind>(), said: [String] = [], startedAt: Int?
        while at < r.distance_m - 30 {
            var d = 0.0, i = 0
            while i < pts.count - 2, d + RouteTracker.meters(pts[i], pts[i + 1]) < at { d += RouteTracker.meters(pts[i], pts[i + 1]); i += 1 }
            let t = (at - d) / max(RouteTracker.meters(pts[i], pts[i + 1]), 1e-6)
            let p = GeoPoint(latitude: pts[i].latitude + t * (pts[i + 1].latitude - pts[i].latitude), longitude: pts[i].longitude + t * (pts[i + 1].longitude - pts[i].longitude))
            let fix = GPSFix(lat: p.latitude, lon: p.longitude, course_deg: RouteTracker.bearing(pts[i], pts[i + 1]), speed_mps: 15, time_s: 1e8 + Double(k))
            at += 15; k += 1
            guard trigger.update(speed_mps: fix.speed_mps, now: fix.time_s, routeActive: false) else { continue }
            startedAt = startedAt ?? k
            let road = matcher.update(fix)
            ahead.update(route: nil, routeID: -1, vehicle: nil, fix: fix, road: road)
            XCTAssertEqual(ahead.state.mode, "free")
            limits += ahead.state.speedLimit?.value != nil ? 1 : 0
            let sel = FreeDriveAlerts.selection(ahead.state, speed_mps: 15, vehicle: nil, cameras: true)
            if let c = sel.chip { chips += 1; kinds.insert(c.kind) }
            if let s = announcer.update(sel, traveled_m: 0, toStep_m: .infinity, legSpeed: 0, speed_mps: 15, busy: false) { said.append(s.text) }
        }
        XCTAssertEqual(startedAt, 5, "four seconds of driving, then on")
        XCTAssertGreaterThan(limits, 300, "the badge has a limit on most of the drive")
        XCTAssertGreaterThan(chips, 10, "chips from the main path: \(kinds)")
        XCTAssertEqual(said.count, Set(said).count, "no sentence twice on this drive: \(said)")
        XCTAssertFalse(said.isEmpty)
        XCTAssertEqual(ahead.horizon.storeErrors, 0)
        print("FREE_DRIVE durham chips=\(chips) kinds=\(kinds.map(\.rawValue).sorted()) said=\(said)")
    }
}
