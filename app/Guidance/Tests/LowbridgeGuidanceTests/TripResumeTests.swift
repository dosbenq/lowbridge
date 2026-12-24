import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

final class TripResumeTests: XCTestCase {
    static var dir: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures") }
    static func route() throws -> Route {
        try JSONDecoder().decode(Route.self, from: Data(contentsOf: dir.appendingPathComponent("durham-raleigh.route.json")))
    }
    func trip(cells: Bool = false, at: Double = 1_000) throws -> SavedTrip {
        var r = try Self.route()
        if r.edge_ids == nil { r.edge_ids = [1, 2, 3] }  // the fixture predates edge ids; a restorable route has them
        let end = r.geometry.coordinates.last!
        return SavedTrip(savedAt: at, destLat: end[1], destLon: end[0], destinationName: "Wade Ave", stops: [SavedStop(lat: 35.9, lon: -78.8, name: "Fuel")],
                         stopsReached: 1, usesCellGraph: cells, route: r)
    }
    func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("nav14-\(UUID().uuidString)") }

    func testRoundTripKeepsTheSameRoute() throws {
        let f = TripFiles(folder: tmp()); defer { f.clear() }
        let t = try trip()
        try f.save(t)
        let back = try XCTUnwrap(f.loadTrip())
        XCTAssertEqual(back.route.distance_m, t.route.distance_m)
        XCTAssertEqual(back.route.geometry.coordinates, t.route.geometry.coordinates)
        XCTAssertEqual(back.route.maneuvers.count, t.route.maneuvers.count)
        XCTAssertEqual(back.route.edge_ids, t.route.edge_ids)
        XCTAssertEqual(back.stops, t.stops); XCTAssertEqual(back.stopsReached, 1); XCTAssertEqual(back.destinationName, "Wade Ave")
    }

    func testStopsPassedIsSavedAndOldFilesStillDecode() throws {
        var t = try trip()
        let old = try JSONEncoder().encode(t)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("stopsPassed"))  // as a file from before the field
        XCTAssertNil(try JSONDecoder().decode(SavedTrip.self, from: old).stopsPassed)
        t.stopsPassed = 1
        let f = TripFiles(folder: tmp()); defer { f.clear() }
        try f.save(t)
        let back = try XCTUnwrap(f.loadTrip())
        XCTAssertEqual(back.stopsPassed, 1)
        var stops = back.stops, reached = back.stopsReached  // what a recalculation on resume does
        StopNumbering.commit(passed: back.stopsPassed ?? 0, stops: &stops, reached: &reached)
        XCTAssertEqual(stops, []); XCTAssertEqual(reached, 2)
    }

    func testPositionFileAndClear() throws {
        let f = TripFiles(folder: tmp())
        try f.save(try trip()); try f.save(SavedPosition(lat: 36, lon: -78.9, at: 1_100, remaining_m: 5_000))
        XCTAssertEqual(f.loadPosition()?.remaining_m, 5_000)
        f.clear()
        XCTAssertNil(f.loadTrip()); XCTAssertNil(f.loadPosition())
    }

    func testCorruptOrMissingFilesAreNoTrip() throws {
        let dir = tmp(); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("active-trip.json"))
        XCTAssertNil(TripFiles(folder: dir).loadTrip())
        XCTAssertNil(TripFiles(folder: tmp()).loadTrip())
    }

    func testOfferedWithinTwoHours() throws {
        let t = try trip(at: 1_000), mid = t.route.geometry.coordinates[t.route.geometry.coordinates.count / 2]
        let pos = SavedPosition(lat: mid[1], lon: mid[0], at: 1_000, remaining_m: 9_000)
        let here = GeoPoint(latitude: mid[1], longitude: mid[0])
        XCTAssertEqual(ResumePolicy.decide(trip: t, position: pos, now: 1_010, here: here, regionGraphReady: true), .offer(restoreRoute: true))
        XCTAssertEqual(ResumePolicy.decide(trip: t, position: pos, now: 1_000 + 7_000, here: here, regionGraphReady: true), .offer(restoreRoute: true))
        XCTAssertEqual(ResumePolicy.decide(trip: t, position: pos, now: 1_000 + 7_300, here: here, regionGraphReady: true), .discard(.tooOld))
    }

    func testDiscardsArrivedAndNoTrip() throws {
        let t = try trip()
        let done = SavedPosition(lat: 0, lon: 0, at: 1_000, remaining_m: 10)
        XCTAssertEqual(ResumePolicy.decide(trip: t, position: done, now: 1_005, here: nil, regionGraphReady: true), .discard(.arrived))
        XCTAssertEqual(ResumePolicy.decide(trip: nil, position: nil, now: 1_005, here: nil, regionGraphReady: true), .discard(.noTrip))
        var old = t; old.version = 99
        XCTAssertEqual(ResumePolicy.decide(trip: old, position: nil, now: 1_005, here: nil, regionGraphReady: true), .discard(.wrongVersion))
    }

    func testRecalculatesWhenFarOffOrCellRouteOrNoRegionGraph() throws {
        let t = try trip()
        let far = GeoPoint(latitude: 35.0, longitude: -80.0)
        XCTAssertEqual(ResumePolicy.decide(trip: t, position: nil, now: 1_005, here: far, regionGraphReady: true), .offer(restoreRoute: false))
        let c = t.route.geometry.coordinates[10]; let near = GeoPoint(latitude: c[1], longitude: c[0])
        XCTAssertEqual(ResumePolicy.decide(trip: t, position: nil, now: 1_005, here: near, regionGraphReady: true), .offer(restoreRoute: true))
        XCTAssertEqual(ResumePolicy.decide(trip: t, position: nil, now: 1_005, here: near, regionGraphReady: false), .offer(restoreRoute: false))
        XCTAssertEqual(ResumePolicy.decide(trip: try trip(cells: true), position: nil, now: 1_005, here: near, regionGraphReady: true), .offer(restoreRoute: false))
    }

    func testDistanceToLine() {
        let line = [[-78.0, 35.0], [-78.0, 35.01]]  // 1.1 km north-south
        XCTAssertEqual(ResumePolicy.distanceToLine(GeoPoint(latitude: 35.005, longitude: -78.001), line), 91, accuracy: 3)  // 0.001 deg lon at 35N
        XCTAssertEqual(ResumePolicy.distanceToLine(GeoPoint(latitude: 35.02, longitude: -78.0), line), 1_113, accuracy: 5)  // past the end
    }

    func testThrottle() {
        var t = SaveThrottle(interval_s: 5)
        XCTAssertTrue(t.due(now: 100)); XCTAssertFalse(t.due(now: 103)); XCTAssertTrue(t.due(now: 105.1))
        XCTAssertTrue(t.due(now: 106, force: true))
    }

    func testSeekPlacesAResumedTripMidRoute() throws {
        let r = try Self.route()
        let line = r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        let mid = line[line.count / 2]
        var fresh = RouteTracker(route: r, line: line)
        let wrong = try XCTUnwrap(fresh.update(mid))
        XCTAssertGreaterThan(wrong.offset_m, 1_000)  // a new tracker only looks near the start: off the route
        var seeded = RouteTracker(route: r, line: line)
        seeded.seek(near: mid)
        let p = try XCTUnwrap(seeded.update(mid))
        XCTAssertLessThan(p.offset_m, 1)
        XCTAssertEqual(p.remaining_m, r.distance_m / 2, accuracy: r.distance_m * 0.25)
        XCTAssertGreaterThan(p.step, 1)
        var m = MatchedRouteTracker(route: r, line: line, matcher: nil)
        m.seekOnFirstFix = true
        let q = try XCTUnwrap(m.update(GPSFix(lat: mid.latitude, lon: mid.longitude, course_deg: nil, speed_mps: 20, time_s: 0)))
        XCTAssertLessThan(q.progress.offset_m, 1); XCTAssertFalse(m.seekOnFirstFix)
    }
}
