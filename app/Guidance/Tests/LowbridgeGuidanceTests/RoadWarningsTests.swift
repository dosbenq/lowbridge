import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-041: the warning chip, the lane-stage hand-off, speed camera legality and spoken alerts that never talk over a turn.
/// Fixtures: two engine routes through the S Gregson St / W Chapel Hill St underpass in Durham (graph 1.3), north to south:
/// a 13 ft truck (3.96 m) that has to go around the 12 ft clearance (and crosses the railroad), and an 11 ft 10 in truck
/// (3.6 m) that fits under the 3.65 m bridge with 5 cm to spare.
final class RoadWarningsTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    func route(_ name: String) throws -> Route {
        try JSONDecoder().decode(Route.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("\(name).route.json")))
    }
    let truck13 = Vehicle(height_m: 3.96, weight_kg: 9000, hgv: true), truck12 = Vehicle(height_m: 3.6, weight_kg: 9000, hgv: true)

    func testTightClearanceIsHighlighted() throws {
        let ws = RoadWarnings.all(route: try route("lb041-tight"), vehicle: truck12, cameras: true)
        let h = try XCTUnwrap(ws.first { $0.kind == .height })
        XCTAssertEqual(h.value, 3.65)
        XCTAssertEqual(h.vehicleValue, 3.6)
        XCTAssertEqual(h.emphasis, .tight)
        // A low truck clears it with room: shown, not highlighted.
        let low = RoadWarnings.all(route: try route("lb041-tight"), vehicle: Vehicle(height_m: 3.0, hgv: true), cameras: true)
        XCTAssertEqual(low.first { $0.kind == .height }?.emphasis, .normal)
    }

    func testAvoidedLimitIsPlacedOnTheRoute() throws {
        let r = try route("lb041-detour")
        let ws = RoadWarnings.all(route: r, vehicle: truck13, cameras: true)
        let a = try XCTUnwrap(ws.first { $0.emphasis == .avoided })
        XCTAssertEqual(a.kind, .height)
        XCTAssertEqual(a.road, "West Chapel Hill Street")
        XCTAssertTrue(a.detail.contains("12 ft 0 in clearance"))
        XCTAssertGreaterThan(a.at_m, 0); XCTAssertLessThan(a.at_m, r.distance_m)
        XCTAssertNotNil(ws.first { $0.kind == .railCrossing })
        XCTAssertEqual(ws.map(\.at_m), ws.map(\.at_m).sorted())
    }

    func testChipPicksHighlightedLimitThenNearest() throws {
        let ws = RoadWarnings.all(route: try route("lb041-tight"), vehicle: truck12, cameras: true)
        // 600 m in: a signal at 645 m and the bridge at 752 m are both in view; the tight bridge wins.
        let s = RoadWarnings.select(ws, traveled_m: 600, speed_mps: 13, laneStage: false, toStep_m: 300)
        XCTAssertEqual(s.chip?.kind, .height)
        XCTAssertEqual(s.distance_m, 152.5, accuracy: 0.1)
        // Past the bridge: the next signal.
        let after = RoadWarnings.select(ws, traveled_m: 840, speed_mps: 13, laneStage: false, toStep_m: 300)
        XCTAssertEqual(after.chip?.kind, .stop)
    }

    func testLookaheadIsShorterInTownThanOnHighways() {
        let town = RoadWarnings.lookahead_m(speed_mps: 13, kind: .railCrossing), highway = RoadWarnings.lookahead_m(speed_mps: 29, kind: .railCrossing)
        XCTAssertLessThan(town, highway)
        XCTAssertEqual(RoadWarnings.lookahead_m(speed_mps: 2, kind: .signals), 150)
        XCTAssertEqual(RoadWarnings.lookahead_m(speed_mps: 60, kind: .signals), 1200)
        XCTAssertGreaterThan(RoadWarnings.lookahead_m(speed_mps: 13, kind: .height), town)
        // A signal 400 m ahead on a 30 mph street waits; on a 65 mph road it shows.
        let w = [RoadWarning(kind: .signals, at_m: 400, location: GeoPoint(latitude: 0, longitude: 0))]
        XCTAssertNil(RoadWarnings.select(w, traveled_m: 0, speed_mps: 13, laneStage: false, toStep_m: 2000).chip)
        XCTAssertNotNil(RoadWarnings.select(w, traveled_m: 0, speed_mps: 29, laneStage: false, toStep_m: 2000).chip)
    }

    /// Concept doc: in the lane stage the lane cue owns the slot. Rail crossings, stop lines and signals on the lane stretch
    /// become markers for the 3D scene; anything else waits until the maneuver is done.
    func testLaneStageHoldsTheSlot() {
        func w(_ k: RoadWarning.Kind, _ at: Double) -> RoadWarning { RoadWarning(kind: k, at_m: at, location: GeoPoint(latitude: 0, longitude: at / 1e5)) }
        let ws = [w(.railCrossing, 300), w(.speedCamera, 400), w(.signals, 700), w(.signals, 1200)]
        let s = RoadWarnings.select(ws, traveled_m: 100, speed_mps: 29, laneStage: true, toStep_m: 700)  // maneuver at 800 m
        XCTAssertNil(s.chip)
        XCTAssertTrue(s.laneStage)
        XCTAssertEqual(s.laneMarkers.map(\.kind), [.railCrossing, .signals])
        XCTAssertEqual(s.held.map(\.kind), [.speedCamera])
        XCTAssertTrue(RoadWarnings.inLaneStage(hasLaneData: true, toStep_m: 805))
        XCTAssertFalse(RoadWarnings.inLaneStage(hasLaneData: true, toStep_m: 806))
        XCTAssertFalse(RoadWarnings.inLaneStage(hasLaneData: false, toStep_m: 100))  // no lane data: no lane stage, the chip keeps its slot
        XCTAssertEqual(RoadWarnings.select(ws, traveled_m: 100, speed_mps: 29, laneStage: false, toStep_m: 700).chip?.kind, .railCrossing)
    }

    /// A tight limit inside an exit or fork window waits too (concept doc); outside the window it shows.
    func testTightLimitWaitsInLaneStage() {
        var h = RoadWarning(kind: .height, at_m: 900, location: GeoPoint(latitude: 0, longitude: 0))
        h.value = 3.65; h.vehicleValue = 3.6; h.emphasis = .tight
        let s = RoadWarnings.select([h], traveled_m: 600, speed_mps: 13, laneStage: true, toStep_m: 90)
        XCTAssertNil(s.chip)
        XCTAssertEqual(s.held, [h])
        XCTAssertTrue(s.inView.isEmpty)
        XCTAssertEqual(RoadWarnings.select([h], traveled_m: 600, speed_mps: 13, laneStage: false, toStep_m: 90).chip, h)
    }

    /// Only lane moments (exits and forks) make a lane stage, not every turn with lane data.
    func testLaneStageComesFromLaneMoments() throws {
        let r = try route("lb041-tight")  // one fork moment: maneuver 3, "Keep left onto North Great Jones Street"
        XCTAssertTrue(RoadWarnings.inLaneStage(route: r, step: 3, toStep_m: 12))
        XCTAssertNotNil(r.maneuvers[2].lane_guidance)  // the right turn onto West Morgan Street has lanes, but no moment
        XCTAssertFalse(RoadWarnings.inLaneStage(route: r, step: 2, toStep_m: 100))
        XCTAssertFalse(RoadWarnings.inLaneStage(route: r, step: 3, toStep_m: 900))
    }

    /// An avoided limit far from the route gets no chip (it would say "Now" nowhere near the bridge).
    func testFarAvoidedLimitHasNoChip() throws {
        var r = try route("lb041-detour")
        XCTAssertEqual(RoadWarnings.all(route: r, vehicle: truck13, cameras: true).filter { $0.emphasis == .avoided }.count, 1)
        r.warnings[0].location = Coordinate(lat: 35.95, lon: -78.95)  // about 6 km away
        XCTAssertEqual(RoadWarnings.all(route: r, vehicle: truck13, cameras: true).filter { $0.emphasis == .avoided }.count, 0)
    }

    func testNearbyDuplicatesMerge() throws {
        let ws = RoadWarnings.all(route: try route("lb041-detour"), vehicle: truck13, cameras: true)
        let signals = ws.filter { $0.kind == .signals }.map(\.at_m)
        for (a, b) in zip(signals, signals.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, RoadWarnings.mergeWithin_m) }
    }

    func testSpeedCameraLegality() {
        XCTAssertTrue(SpeedCameraAlerts.enabled(country: "US", setting: nil))
        XCTAssertFalse(SpeedCameraAlerts.enabled(country: "US", setting: false))   // off anywhere
        XCTAssertFalse(SpeedCameraAlerts.enabled(country: "CH", setting: true))    // a stored "on" never carries into a ban
        XCTAssertFalse(SpeedCameraAlerts.enabled(country: "de", setting: nil))
        XCTAssertFalse(SpeedCameraAlerts.enabled(country: "FR", setting: true))
        XCTAssertFalse(SpeedCameraAlerts.enabled(country: "ZZ", setting: nil))     // unknown: off by default
        XCTAssertFalse(SpeedCameraAlerts.enabled(country: "CA", setting: nil))     // not checked yet: unknown
        XCTAssertTrue(SpeedCameraAlerts.enabled(country: "ZZ", setting: true))
        var r = try! route("lb041-tight")
        r.road_features = try! JSONDecoder().decode([RoadFeature].self, from: Data(#"[{"type":"speed_camera","distance_m":50,"length_m":0,"location":{"lat":0,"lon":0},"applies_to":"this_direction","detail":"45 mph","osm_way_id":1}]"#.utf8))
        XCTAssertEqual(RoadWarnings.all(route: r, vehicle: nil, cameras: true).map(\.kind), [.speedCamera])
        XCTAssertEqual(RoadWarnings.all(route: r, vehicle: nil, cameras: false).map(\.kind), [])
    }

    func testSchoolZoneFromConditionalLimit() throws {
        var r = try route("lb041-tight")
        r.road_features = []
        r.speed_limits = try JSONDecoder().decode([SpeedLimit].self, from: Data(#"[{"from_m":200,"to_m":500,"value":35,"unit":"mph","source":"maxspeed","conditions":[{"value":25,"unit":"mph","when":"school"}]}]"#.utf8))
        XCTAssertEqual(RoadWarnings.all(route: r, vehicle: nil, cameras: true).map(\.kind), [.schoolZone])
    }

    // MARK: spoken alerts

    func sel(_ k: RoadWarning.Kind, _ d: Double, at: Double = 0) -> RoadWarnings.Selection {
        var s = RoadWarnings.Selection()
        s.chip = RoadWarning(kind: k, at_m: at + d, location: GeoPoint(latitude: 35.99, longitude: -78.9))
        s.distance_m = d
        s.inView = [s.chip!]
        return s
    }

    /// The chip shows the nearest (a signal), but the rail crossing just past it is still said.
    func testSpeaksTheRailCrossingBehindASignal() {
        let g = GeoPoint(latitude: 35.99, longitude: -78.9)
        let ws = [RoadWarning(kind: .signals, at_m: 706, location: g), RoadWarning(kind: .railCrossing, at_m: 741.7, location: GeoPoint(latitude: 35.98, longitude: -78.9))]
        let s = RoadWarnings.select(ws, traveled_m: 500, speed_mps: 13.4, laneStage: false, toStep_m: 699)
        XCTAssertEqual(s.chip?.kind, .signals)
        var a = RoadWarningAnnouncer()
        XCTAssertEqual(a.update(s, traveled_m: 500, toStep_m: 699, legSpeed: 13.4, speed_mps: 13.4, busy: false)?.text, "Railroad crossing in 800 feet")
    }

    func testAlertSpokenOnceWhenNoTurnIsNear() {
        var a = RoadWarningAnnouncer()
        let p = a.update(sel(.railCrossing, 250), traveled_m: 0, toStep_m: 1500, legSpeed: 13, speed_mps: 13, busy: false)
        XCTAssertEqual(p?.text, "Railroad crossing in 800 feet")
        XCTAssertNil(a.update(sel(.railCrossing, 200), traveled_m: 0, toStep_m: 1450, legSpeed: 13, speed_mps: 13, busy: false))
        // A reroute: same place, new route distance. Still said once.
        XCTAssertNil(a.update(sel(.railCrossing, 190, at: 999), traveled_m: 999, toStep_m: 900, legSpeed: 13, speed_mps: 13, busy: false))
    }

    func testAlertNeverTalksOverATurn() {
        var a = RoadWarningAnnouncer()
        // City street (leg 7 m/s): turn prompts at 250 m and 60 m. At 290 m the 250 m prompt is 40 m (under 8 s) away: hold.
        XCTAssertNil(a.update(sel(.railCrossing, 200), traveled_m: 0, toStep_m: 290, legSpeed: 7, speed_mps: 7, busy: false))
        // The 250 m prompt was just crossed: hold.
        XCTAssertNil(a.update(sel(.railCrossing, 180), traveled_m: 0, toStep_m: 240, legSpeed: 7, speed_mps: 7, busy: false))
        // Something is being spoken: hold.
        XCTAssertNil(a.update(sel(.railCrossing, 150), traveled_m: 0, toStep_m: 180, legSpeed: 7, speed_mps: 7, busy: true))
        // In the turn (under the last, "at the turn" threshold): the next maneuver's prompt comes right after. Hold.
        XCTAssertFalse(RoadWarningAnnouncer.turnQuiet(toStep_m: 46, legSpeed: 7, speed_mps: 13))
        // Clear of both prompts and quiet: speak.
        XCTAssertNotNil(a.update(sel(.railCrossing, 120), traveled_m: 0, toStep_m: 170, legSpeed: 7, speed_mps: 7, busy: false))
    }

    func testHeldAlertIsDroppedWhenTooLate() {
        var a = RoadWarningAnnouncer()
        XCTAssertNil(a.update(sel(.railCrossing, 20), traveled_m: 0, toStep_m: 2000, legSpeed: 13, speed_mps: 13, busy: false))  // 1.5 s away
        XCTAssertNil(a.update(sel(.railCrossing, 200), traveled_m: 0, toStep_m: 2000, legSpeed: 13, speed_mps: 13, busy: false))  // used up
    }

    func testOnlyImportantKindsAreSpokenAndSettingsApply() {
        var a = RoadWarningAnnouncer()
        XCTAssertNil(a.update(sel(.signals, 250), traveled_m: 0, toStep_m: 2000, legSpeed: 13, speed_mps: 13, busy: false))
        XCTAssertNil(a.update(sel(.stop, 250), traveled_m: 0, toStep_m: 2000, legSpeed: 13, speed_mps: 13, busy: false))
        a.enabled = false
        XCTAssertNil(a.update(sel(.speedCamera, 250), traveled_m: 0, toStep_m: 2000, legSpeed: 13, speed_mps: 13, busy: false))
        a.enabled = true; a.muted = true
        XCTAssertEqual(a.update(sel(.speedCamera, 250), traveled_m: 0, toStep_m: 2000, legSpeed: 13, speed_mps: 13, busy: false)?.audible, false)
    }

    func testTexts() {
        var h = RoadWarning(kind: .height, at_m: 0, location: GeoPoint(latitude: 0, longitude: 0)); h.value = 3.65
        XCTAssertEqual(RoadWarningAnnouncer.text(h, distance_m: 400), "Low clearance, 12 feet, in a quarter mile")
        XCTAssertEqual(RoadWarningFormat.sign(.height, 3.65, metric: false), "12′0″")
        XCTAssertEqual(RoadWarningFormat.sign(.height, 3.65, metric: true), "3.65 m")
        XCTAssertEqual(RoadWarningFormat.sign(.weight, 9071.8474, metric: false), "10 T")
        h.emphasis = .avoided; h.road = "W Chapel Hill St"
        XCTAssertEqual(RoadWarningAnnouncer.text(h, distance_m: 400), "Route avoids a low clearance on W Chapel Hill St")
    }
}
