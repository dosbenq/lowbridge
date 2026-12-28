import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

/// Speed cameras, posted limit drops and the driver's own police spots.
final class SlowDownSpotsTests: XCTestCase {
    /// A straight road north, one vertex every ~111 m.
    let north = (0...20).map { GeoPoint(latitude: 36 + Double($0) * 0.001, longitude: -79) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ s: Double) -> Date { now.addingTimeInterval(-s) }
    func point(_ m: Double, east: Double = 0) -> GeoPoint {
        GeoPoint(latitude: 36 + m / 111_320, longitude: -79 + east / (111_320 * cos(36 * .pi / 180)))
    }
    func decode<T: Decodable>(_ json: String) -> T { try! JSONDecoder().decode(T.self, from: Data(json.utf8)) }
    func limit(_ from: Double, _ to: Double, _ v: Int) -> SpeedLimit { decode(#"{"from_m":\#(from),"to_m":\#(to),"value":\#(v),"unit":"mph","source":"maxspeed","conditions":[]}"#) }

    func testAFreshReportIsNotPlayedBackAndAnOldOneExpires() {
        var r = PoliceReports()
        r.add(at: point(500), course: 0, now: ago(60))
        XCTAssertTrue(r.spots(now: now).isEmpty)
        XCTAssertEqual(r.spots(now: now.addingTimeInterval(600)).count, 1)
        XCTAssertTrue(r.spots(now: now.addingTimeInterval(PoliceReports.maxAge_s + 100)).isEmpty)
    }

    func testReportsAtOnePlaceTheSameWayAreOneSpot() throws {
        var r = PoliceReports()
        r.add(at: point(500), course: 2, now: ago(30 * 86400))
        r.add(at: point(560), course: 355, now: ago(3 * 86400))
        r.add(at: point(520), course: 180, now: ago(2 * 86400))  // the other direction
        let spots = r.spots(now: now)
        XCTAssertEqual(spots.count, 2)
        let mine = try XCTUnwrap(spots.first { $0.course == 355 })
        XCTAssertEqual(mine.times, 2)
        XCTAssertEqual(mine.last, ago(3 * 86400))
    }

    func testUndoOtherSideAndClear() {
        var r = PoliceReports()
        let a = r.add(at: point(500), course: 0, now: ago(86400)), b = r.add(at: point(900), course: 0, now: ago(86400))
        r.setOtherSide(a.id, true)
        XCTAssertEqual(r.spots(now: now).filter(\.otherSide).count, 1)
        r.remove(b.id)
        XCTAssertEqual(r.all.map(\.id), [a.id])
        r.clear()
        XCTAssertTrue(r.all.isEmpty)
    }

    func testSavedAndLoaded() throws {
        var r = PoliceReports()
        r.add(at: point(500), course: nil, now: ago(86400))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("police-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try r.save(url)
        XCTAssertEqual(PoliceReports.load(url), r)
        XCTAssertTrue(PoliceReports.load(url.appendingPathExtension("none")).all.isEmpty)
    }

    func testASpotIsPlacedOnlyWhereTheRoutePassesItTheSameWay() throws {
        func spot(_ p: GeoPoint, _ course: Double?) -> PoliceSpot { PoliceSpot(location: p, course: course, times: 1, last: now, otherSide: false) }
        let w = try XCTUnwrap(SlowDown.police([spot(point(750, east: 20), 0)], line: north).first)
        XCTAssertEqual(w.at_m, 750, accuracy: 3)  // between two vertices
        XCTAssertEqual(w.kind, .policeSeen)
        XCTAssertTrue(SlowDown.police([spot(point(750), 180)], line: north).isEmpty, "seen heading the other way")
        XCTAssertTrue(SlowDown.police([spot(point(750, east: 80), 0)], line: north).isEmpty, "a parallel road")
        XCTAssertEqual(SlowDown.police([spot(point(750), nil)], line: north).count, 1)
    }

    func testFreeDriveCountsOnlyASpotAhead() {
        let s = PoliceSpot(location: point(800), course: 0, times: 1, last: now, otherSide: false)
        XCTAssertEqual(SlowDown.police([s], from: point(300), course: 0).first?.at_m ?? 0, 500, accuracy: 3)
        XCTAssertTrue(SlowDown.police([s], from: point(1000), course: 0).isEmpty, "behind")
        XCTAssertTrue(SlowDown.police([s], from: point(300, east: 60), course: 0).isEmpty, "off to the side")
        XCTAssertTrue(SlowDown.police([s], from: point(1300), course: 180).isEmpty, "seen heading the other way")
    }

    func testOnlyARealDropInThePostedLimitCounts() {
        let ws = SlowDown.drops([limit(0, 400, 55), limit(400, 450, 45), limit(450, 900, 45), limit(900, 1200, 40), limit(1600, 1900, 25),
                                 limit(1900, 1950, 10)], line: north)
        XCTAssertEqual(ws.map(\.at_m), [400])  // 45→40 is small; 40→25 has 400 m of unknown limit between; 25→10 lasts 50 m
        XCTAssertEqual(ws.first?.limit, 45)
    }

    func testRouteWarningsCarryTheLimitAtTheSpot() throws {
        var route: Route = decode(#"{"distance_m":2200,"duration_s":100,"geometry":{"type":"LineString","coordinates":[]},"snapped_origin":{"lat":36,"lon":-79},"snapped_destination":{"lat":36.02,"lon":-79},"maneuvers":[],"warnings":[]}"#)
        route.geometry.coordinates = north.map { [$0.longitude, $0.latitude] }
        route.speed_limits = [limit(0, 600, 55), limit(600, 2200, 35)]
        let spot = PoliceSpot(location: point(900), course: 0, times: 2, last: ago(86400), otherSide: false)
        let ws = RoadWarnings.all(route: route, vehicle: nil, cameras: true, police: [spot])
        XCTAssertEqual(ws.map(\.kind), [.speedDrop, .policeSeen])
        XCTAssertEqual(ws[1].limit, 35)
        XCTAssertEqual(ws[1].times, 2)
    }

    private func spot(_ k: RoadWarning.Kind, _ at: Double, limit: Int? = 35) -> RoadWarning {
        var w = RoadWarning(kind: k, at_m: at, location: point(at))
        w.limit = limit; w.limitUnit = limit == nil ? nil : "mph"
        return w
    }

    func testACameraOutranksANearerStopSign() {
        let ws = [spot(.stop, 100), spot(.speedCamera, 250)]
        XCTAssertEqual(RoadWarnings.select(ws, traveled_m: 0, speed_mps: 13, laneStage: false, toStep_m: 2000).chip?.kind, .speedCamera)
        let rail = [spot(.railCrossing, 100), spot(.speedCamera, 250)]
        XCTAssertEqual(RoadWarnings.select(rail, traveled_m: 0, speed_mps: 13, laneStage: false, toStep_m: 2000).chip?.kind, .railCrossing)
    }

    func testAPoliceSpotStaysInViewInTheLaneStage() {
        let ws = [spot(.speedDrop, 200), spot(.policeSeen, 300)]
        let s = RoadWarnings.select(ws, traveled_m: 0, speed_mps: 29, laneStage: true, toStep_m: 700)
        XCTAssertEqual(s.chip?.kind, .policeSeen)
        XCTAssertTrue(s.compact)
        XCTAssertEqual(s.held.map(\.kind), [.speedDrop])
        XCTAssertEqual(MapSigns.visible(ws + [spot(.stop, 400)], traveled_m: 0, laneStage: true).map(\.kind), [.policeSeen])
    }

    func testWordsNeverSayPoliceAreThereNow() {
        var w = spot(.policeSeen, 400)
        w.times = 1; w.reportedAt = ago(21 * 86400)
        XCTAssertEqual(RoadWarningAnnouncer.text(w, distance_m: 402), "Past police spot in a quarter mile. Limit 35")
        let c = SlowDownCardText.make(w, distance_m: 402, speed_mps: 20, roadSpeed_mps: 29, margin: 5, now: now)
        XCTAssertEqual(c.title, "Police seen before")
        XCTAssertEqual(c.note, "You, 3 weeks ago. Not live.")
        XCTAssertEqual(c.line, "Limit 35 · you're at 45")
        XCTAssertTrue(c.over)
        XCTAssertGreaterThan(c.progress, 0.3); XCTAssertLessThan(c.progress, 0.7)
        // No limit posted: nothing is made up.
        let bare = SlowDownCardText.make(spot(.speedCamera, 400, limit: nil), distance_m: 100, speed_mps: 40, roadSpeed_mps: 29, margin: 5, now: now)
        XCTAssertNil(bare.line)
        XCTAssertFalse(bare.over)
    }

    private func say(_ a: inout RoadWarningAnnouncer, _ w: RoadWarning, at t: Double, measured: Double?) -> String? {
        var s = RoadWarnings.Selection()
        s.inView = [w]
        return a.update(s, traveled_m: t, toStep_m: 5000, legSpeed: 20, speed_mps: 20, busy: false, measured_mps: measured)?.text
    }

    func testTooFastIsToldOnceMoreCloseToTheSpot() {
        var a = RoadWarningAnnouncer()
        let w = spot(.speedCamera, 1000)
        XCTAssertEqual(say(&a, w, at: 600, measured: 20), "Speed camera in a quarter mile. Limit 35")
        XCTAssertNil(say(&a, w, at: 650, measured: 20))
        XCTAssertEqual(say(&a, w, at: 850, measured: 20), "Slow to 35. Speed camera just ahead.")
        XCTAssertNil(say(&a, w, at: 880, measured: 20))
    }

    func testAtTheLimitThereIsNoSecondCallAndNoWordAboutADrop() {
        var a = RoadWarningAnnouncer()
        XCTAssertNotNil(say(&a, spot(.speedCamera, 1000), at: 600, measured: 15))
        XCTAssertNil(say(&a, spot(.speedCamera, 1000), at: 850, measured: 15))
        XCTAssertNil(say(&a, spot(.speedDrop, 2000), at: 1700, measured: 15))
        XCTAssertNil(say(&a, spot(.speedDrop, 2000), at: 1700, measured: nil), "no GPS speed: not judged too fast")
        XCTAssertEqual(say(&a, spot(.speedDrop, 2000), at: 1700, measured: 20), "Speed limit drops to 35 in 1000 feet")
    }

    func testAFirstAlertThatIsAlreadyCloseIsNotRepeated() {
        var a = RoadWarningAnnouncer()
        XCTAssertNotNil(say(&a, spot(.policeSeen, 1000), at: 800, measured: 20))
        XCTAssertNil(say(&a, spot(.policeSeen, 1000), at: 850, measured: 20))
    }
}

/// The official camera lists shipped with the app.
final class CameraListTests: XCTestCase {
    let north = (0...20).map { GeoPoint(latitude: 36 + Double($0) * 0.001, longitude: -79) }
    func camera(_ m: Double, east: Double = 0, _ headings: [Double], limit: Int? = 30) -> ListedCamera {
        ListedCamera(location: GeoPoint(latitude: 36 + m / 111_320, longitude: -79 + east / (111_320 * cos(36 * .pi / 180))), headings: headings, limit_mph: limit)
    }

    func testTheBundledListLoads() {
        let all = CameraList.bundled
        XCTAssertGreaterThan(all.count, 500)
        XCTAssertTrue(all.allSatisfy { $0.location.latitude > 24 && $0.location.latitude < 50 && $0.location.longitude < -66 })
        XCTAssertTrue(all.allSatisfy { $0.headings.allSatisfy { $0 >= 0 && $0 < 360 } })
    }

    func testOnlyAWatchedDirectionOnThisRoadCounts() {
        let ws = CameraList.along([camera(500, [0]), camera(900, [180]), camera(1300, east: 25, []), camera(1500, east: 10, []),
                                   camera(1700, east: 60, [0]), camera(1900, [90, 270])], line: north)
        XCTAssertEqual(ws.count, 2)
        XCTAssertEqual(ws.first?.at_m ?? 0, 500, accuracy: 3)
        XCTAssertEqual(ws.last?.at_m ?? 0, 1500, accuracy: 3)
        XCTAssertEqual(ws.first?.limit, 30)
    }

    func testARealListedCameraIsFoundFromTheRoadItWatches() throws {
        let c = try XCTUnwrap(CameraList.bundled.first { $0.headings == [0] })
        let line = [-300.0, 300].map { GeoPoint(latitude: c.location.latitude + $0 / 111_320, longitude: c.location.longitude) }
        XCTAssertEqual(CameraList.along(CameraList.bundled, line: line).first?.at_m ?? 0, 300, accuracy: 60)
    }

    func testFreeDriveSeesOnlyWhatIsAhead() {
        let c = camera(800, [0])
        let from = { (m: Double) in GeoPoint(latitude: 36 + m / 111_320, longitude: -79) }
        XCTAssertEqual(CameraList.ahead([c], from: from(300), course: 0).first?.at_m ?? 0, 500, accuracy: 3)
        XCTAssertTrue(CameraList.ahead([c], from: from(900), course: 0).isEmpty)
        XCTAssertTrue(CameraList.ahead([c], from: from(1300), course: 180).isEmpty, "watches the other direction")
    }

    func testTheMapAndTheListAreOneCameraAndTheLimitIsKept() throws {
        var route: Route = try JSONDecoder().decode(Route.self, from: Data(#"{"distance_m":2200,"duration_s":100,"geometry":{"type":"LineString","coordinates":[]},"snapped_origin":{"lat":36,"lon":-79},"snapped_destination":{"lat":36.02,"lon":-79},"maneuvers":[],"warnings":[],"road_features":[{"type":"speed_camera","distance_m":720,"length_m":0,"location":{"lat":36.0065,"lon":-79},"applies_to":"all","detail":"","osm_way_id":1}]}"#.utf8))
        route.geometry.coordinates = north.map { [$0.longitude, $0.latitude] }
        let ws = RoadWarnings.all(route: route, vehicle: nil, cameras: true, listed: [camera(780, [0])])
        XCTAssertEqual(ws.map(\.kind), [.speedCamera])
        XCTAssertEqual(ws.first?.limit, 30)
        XCTAssertTrue(RoadWarnings.all(route: route, vehicle: nil, cameras: false, listed: [camera(780, [0])]).isEmpty)
    }
}
