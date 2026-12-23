import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// NAV-23: traffic on the map. Classes, which tiles a view needs, what is drawn, and the request budget under a virtual clock with a stub
/// transport that answers like TomTom (`max-age=60`). Nothing leaves the machine.
final class TrafficMapTests: XCTestCase {
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var calls = 0, pieces: [SyntheticFlow.Piece] = [], cacheControl: String? = "public, max-age=60", fail = false
        var transport: LiveTraffic.Transport {
            { [self] id, _ in
                try lock.withLock {
                    calls += 1
                    if fail { throw Offline() }
                    return (SyntheticFlow.tile(id, SyntheticFlow.touching(id, pieces)), cacheControl)
                }
            }
        }
    }

    // Chicago, Loop.
    static let lat = 41.8781, lon = -87.6298
    func view(zoom: Double = 14, half_m: Double = 1500, lat: Double = lat, lon: Double = lon) -> TrafficMapView {
        let dLat = half_m / 110_574, dLon = half_m / (111_320 * cos(lat * .pi / 180))
        return TrafficMapView(south: lat - dLat, west: lon - dLon, north: lat + dLat, east: lon + dLon, lat: lat, lon: lon, zoom: zoom)
    }
    func rig(_ policy: TrafficMapPolicy = .init()) -> (Counter, Clock, LiveTraffic, TrafficMapStore) {
        let c = Counter(), clk = Clock()
        return (c, clk, LiveTraffic(transport: c.transport, clock: clk.now), TrafficMapStore(policy: policy, clock: clk.now))
    }
    func jam(rel: Double = 0.3, closed: Bool = false) -> SyntheticFlow.Piece {
        SyntheticFlow.Piece(pts: [(Self.lat, Self.lon - 0.004), (Self.lat, Self.lon + 0.004)], rel: rel, closed: closed, id: "j\(rel)\(closed)")
    }

    func testClassesFollowRelativeSpeedAndClosuresWin() {
        XCTAssertNil(TrafficClass.of(relative: 0.95, closed: false))
        XCTAssertNil(TrafficClass.of(relative: 0.7, closed: false))
        XCTAssertEqual(TrafficClass.of(relative: 0.69, closed: false), .slow)
        XCTAssertEqual(TrafficClass.of(relative: 0.44, closed: false), .heavy)
        XCTAssertEqual(TrafficClass.of(relative: 0.19, closed: false), .stopped)
        XCTAssertEqual(TrafficClass.of(relative: 0.9, closed: true), .closed)
        XCTAssertNil(TrafficClass.of(relative: nil, closed: false))
    }

    func testVisibleTilesNeedZoom12ByCenterAndAreCapped() {
        XCTAssertTrue(TrafficMap.visibleTiles(view(zoom: 11.9)).isEmpty)
        let near = TrafficMap.visibleTiles(view(zoom: 14))
        XCTAssertTrue((1...4).contains(near.count))
        XCTAssertEqual(near.first, TileID.containing(lat: Self.lat, lon: Self.lon, z: 12), "the tile under the centre comes first")
        // A tilted camera that sees 60 km each way still asks for at most maxTiles, and only within 12 km of the centre.
        let far = TrafficMap.visibleTiles(view(zoom: 13, half_m: 60_000))
        XCTAssertEqual(far.count, TrafficMapPolicy().maxTiles)
        let near2 = TrafficMap.visibleTiles(view(zoom: 13, half_m: 60_000), policy: { var p = TrafficMapPolicy(); p.maxTiles = 100; return p }())
        XCTAssertLessThanOrEqual(near2.count, 25, "24 km square at most")
    }

    func testSlowedAndClosedRoadsAreDrawnFreeFlowIsNot() async throws {
        let (c, _, live, store) = rig()
        c.pieces = [jam(rel: 0.1), jam(rel: 0.9), jam(rel: 0.1, closed: true)]
        let f = await store.update(live: live, key: "k", view: view(), active: true)
        XCTAssertGreaterThan(f.sent, 0)
        let json = try JSONSerialization.jsonObject(with: f.geojson) as! [String: Any]
        let cs = (json["features"] as! [[String: Any]]).map { ($0["properties"] as! [String: Int])["c"]! }.sorted()
        XCTAssertEqual(cs, [3, 4], "stopped and closed; the 90% road is not drawn")
        XCTAssertEqual(f.segments, 2)
    }

    func testNoKeyOrLowZoomMeansNoRequestAndNothingDrawn() async {
        let (c, _, live, store) = rig()
        c.pieces = [jam()]
        var f = await store.update(live: live, key: nil, view: view(), active: true)
        XCTAssertTrue(f.hidden); XCTAssertEqual(f.segments, 0)
        f = await store.update(live: live, key: "k", view: view(zoom: 10), active: true)
        XCTAssertTrue(f.hidden)
        XCTAssertEqual(c.calls, 0)
    }

    func testATileIsAskedForAgainJustBeforeItsMaxAgeEndsAndNeverEarlier() async {
        let (c, clk, live, store) = rig()
        c.pieces = [jam()]
        let v = view(zoom: 14), t0 = clk.t
        var f = await store.update(live: live, key: "k", view: v, active: true)
        let first = c.calls
        XCTAssertGreaterThan(first, 0); XCTAssertEqual(f.segments, 1)
        clk.t = t0 + 40  // 20 s of its 60 s left: nothing, and the lines are still on the map
        f = await store.update(live: live, key: "k", view: v, active: true)
        XCTAssertEqual(c.calls, first); XCTAssertEqual(f.segments, 1)
        clk.t = t0 + 54  // 6 s left: asked for again, so the map does not go empty
        f = await store.update(live: live, key: "k", view: v, active: true)
        XCTAssertEqual(c.calls, first * 2); XCTAssertEqual(f.segments, 1)
    }

    func testParkedMeansNoRequestAndTheLinesRunOutAtMaxAge() async {
        let (c, clk, live, store) = rig()
        c.pieces = [jam()]
        let v = view(zoom: 14), t0 = clk.t
        _ = await store.update(live: live, key: "k", view: v, active: true)
        let first = c.calls
        clk.t = t0 + 30
        var f = await store.update(live: live, key: "k", view: v, active: false)
        XCTAssertEqual(f.segments, 1, "still within max-age")
        clk.t = t0 + 61
        f = await store.update(live: live, key: "k", view: v, active: false)
        XCTAssertEqual(f.segments, 0, "dropped at max-age, not kept ten minutes")
        for _ in 0..<720 { clk.t += 5; f = await store.update(live: live, key: "k", view: v, active: false) }
        XCTAssertEqual(c.calls, first, "an hour parked: nothing asked for")
        XCTAssertEqual(f.segments, 0)
    }

    func testAFailedRefreshHidesTheExpiredLinesInsteadOfShowingOldTraffic() async {
        let (c, clk, live, store) = rig()
        c.pieces = [jam()]
        let v = view(zoom: 14), t0 = clk.t
        _ = await store.update(live: live, key: "k", view: v, active: true)
        c.fail = true  // network lost
        clk.t = t0 + 54
        var f = await store.update(live: live, key: "k", view: v, active: true)
        XCTAssertEqual(f.segments, 1, "the old lines are valid for six more seconds")
        clk.t = t0 + 61
        f = await store.update(live: live, key: "k", view: v, active: true)
        XCTAssertEqual(f.segments, 0)
        XCTAssertTrue(f.changed)
    }

    func testATileWithoutMaxAgeIsNeverKept() async {
        let (c, _, live, store) = rig()
        c.pieces = [jam()]; c.cacheControl = "no-store"
        let f = await store.update(live: live, key: "k", view: view(), active: true)
        XCTAssertEqual(f.segments, 0)
        let again = await store.update(live: live, key: "k", view: view(), active: true)
        XCTAssertEqual(again.sent, 0, "and not hammered: a wait before the next try")
    }

    func testAnUnchangedFrameIsNotRebuilt() async {
        let (c, clk, live, store) = rig()
        c.pieces = [jam()]
        let v = view(zoom: 14)
        let a = await store.update(live: live, key: "k", view: v, active: true)
        XCTAssertTrue(a.changed)
        clk.t += 5
        let b = await store.update(live: live, key: "k", view: v, active: true)
        XCTAssertFalse(b.changed); XCTAssertEqual(b.segments, a.segments)
    }

    func testTilesReroutingJustFetchedAreDrawnWithoutARequest() async {
        let (c, _, live, store) = rig()
        c.pieces = [jam()]
        let ids = TrafficMap.visibleTiles(view())
        _ = await live.tiles(ids, key: "k")  // the reroute loop
        let before = c.calls
        let f = await store.update(live: live, key: "k", view: view(), active: true)
        XCTAssertEqual(c.calls, before)
        XCTAssertEqual(f.sent, 0)
        XCTAssertEqual(f.segments, 1)
        // peekOnly never asks, even for a tile nobody fetched.
        let g = await store.update(live: live, key: "k", view: view(lat: 41.95, lon: -87.4), active: true, peekOnly: true)
        XCTAssertEqual(g.sent, 0); XCTAssertEqual(c.calls, before)
    }

    func testHourlyCapStopsPanning() async {
        var p = TrafficMapPolicy(); p.hourlyCap = 20
        let (c, clk, live, store) = rig(p)
        c.pieces = [jam()]
        var paused = false
        // A driver who keeps panning to new places: a new view every 10 s for an hour.
        for i in 0..<360 {
            clk.t += 10
            let f = await store.update(live: live, key: "k", view: view(lat: Self.lat + Double(i) * 0.03, lon: Self.lon), active: true)
            paused = paused || f.paused
        }
        XCTAssertLessThanOrEqual(c.calls, 20)
        XCTAssertTrue(paused)
        let n = await store.sentLastHour()
        XCTAssertLessThanOrEqual(n, 20)
    }

    func testAFailedTileIsRetriedNoSoonerThanThirtySeconds() async {
        let (c, clk, live, store) = rig()
        c.fail = true
        let v = view(zoom: 14)
        _ = await store.update(live: live, key: "k", view: v, active: true)
        let first = c.calls
        for _ in 0..<5 { clk.t += 5; _ = await store.update(live: live, key: "k", view: v, active: true) }
        XCTAssertEqual(c.calls, first)
        clk.t += 10
        _ = await store.update(live: live, key: "k", view: v, active: true)
        XCTAssertEqual(c.calls, first * 2)
    }

    // MARK: monthly allowance

    func quota(_ start: Int, _ clk: Clock) -> (TrafficQuota, () -> (String, Int)?) {
        final class Box: @unchecked Sendable { var v: (String, Int)? }
        let box = Box(); box.v = (TrafficQuota.label(clk.t), start)
        return (TrafficQuota(load: { box.v.map { (month: $0.0, count: $0.1) } }, save: { box.v = ($0, $1) }), { box.v })
    }

    func testTheMapStopsAt85PercentOfTheMonthAndReroutingAt95() async {
        let c = Counter(), clk = Clock()
        c.pieces = [jam()]
        let ids = TrafficMap.visibleTiles(view(zoom: 14))
        XCTAssertEqual(ids.count, 2)
        // 1 request would still fit under 85%, the map's batch of 2 does not: nothing is sent.
        let (q, saved) = quota(169_999, clk)
        let live = LiveTraffic(transport: c.transport, clock: clk.now, quota: q)
        let f = await TrafficMapStore(clock: clk.now).update(live: live, key: "k", view: view(zoom: 14), active: true)
        XCTAssertEqual(c.calls, 0); XCTAssertTrue(f.paused)
        // Rerouting may go on to 95%.
        _ = await live.tiles(ids, key: "k")
        XCTAssertEqual(c.calls, 2)
        XCTAssertEqual(saved()?.1, 170_001, "the count is saved")
        let (q2, _) = quota(189_998, clk)
        let live2 = LiveTraffic(transport: c.transport, clock: clk.now, quota: q2)
        let before = c.calls
        _ = await live2.tiles(ids, key: "k")
        XCTAssertEqual(c.calls, before + 2, "up to 190,000")
        clk.t += 61
        _ = await live2.tiles(ids, key: "k")
        XCTAssertEqual(c.calls, before + 2, "then nothing")
    }

    func testTheCountStartsOverInANewMonthAndSurvivesARelaunch() {
        let clk = Clock()
        let (q, saved) = quota(150_000, clk)
        XCTAssertEqual(q.used(now: clk.t), 150_000)
        q.add(5, now: clk.t)
        XCTAssertEqual(saved()?.1, 150_005)
        XCTAssertFalse(q.allows(60_000, map: false, now: clk.t))
        XCTAssertTrue(q.allows(60_000, map: false, now: clk.t + 40 * 86_400))
        XCTAssertEqual(q.used(now: clk.t + 40 * 86_400), 0)
    }

    // MARK: request budget of an hour's drive

    /// A straight 130 km road east from the Chicago suburbs at 29 m/s (65 mph), as a `Route` for the engine's own corridor rule.
    static func highway(km: Double = 130) -> Route {
        let lat = 41.88, lon0 = -88.4, dLon = 1000 / (111_320 * cos(lat * .pi / 180))
        let pts = (0...Int(km)).map { "[\(lon0 + Double($0) * dLon),\(lat)]" }.joined(separator: ",")
        let json = """
        {"distance_m":\(km * 1000),"duration_s":\(km * 1000 / 29),"geometry":{"type":"LineString","coordinates":[\(pts)]},
         "snapped_origin":{"lat":\(lat),"lon":\(lon0)},"snapped_destination":{"lat":\(lat),"lon":\(lon0 + km * dLon)},"maneuvers":[],"warnings":[]}
        """
        return try! JSONDecoder().decode(Route.self, from: Data(json.utf8))
    }

    struct Hour { var reroute = 0, map = 0, cached = 0 }

    /// Drives one hour at 1 s steps. The reroute loop refreshes the corridor ahead every `rerouteEvery` s (180 s today, as `TrafficRerouter`
    /// does; the map redraws from those tiles at once); the map layer takes a pass every 5 s with the view `halfSpan_m` around the car.
    /// `mapOn: false` is rerouting alone.
    func drive(mapOn: Bool, halfSpan_m: Double, zoom: Double = 15, moving: Bool = true, rerouteEvery: Int = 180) async -> Hour {
        let (c, clk, live, store) = rig()
        c.pieces = []
        let route = Self.highway()
        var along = 0.0, h = Hour(), mapCalls = 0
        let start = clk.t
        var step = 0, gate = TrafficRefreshGate()
        while clk.t - start < 3600 {
            clk.t += 1; step += 1
            if moving { along += 29 }
            gate.note(along_m: along, now: clk.t)
            let (lat, lon) = (41.88, -88.4 + along / (111_320 * cos(41.88 * .pi / 180)))
            if step % rerouteEvery == 1, gate.moving(now: clk.t) {  // rerouting refreshes only while the car moves (NAV-23b)
                let ids = Array(Engine.corridorTiles(route: route, from_m: along).prefix(LiveTraffic.maxTiles))
                let before = c.calls
                _ = await live.fetch(ids, key: "k", reuseWithin_s: rerouteEvery >= 180 ? .infinity : LiveTraffic.reuse_s)  // as `overlay(for:)` does today
                h.reroute += c.calls - before
                if mapOn { _ = await store.update(live: live, key: "k", view: view(zoom: zoom, half_m: halfSpan_m, lat: lat, lon: lon), active: moving, peekOnly: true) }
            }
            if mapOn && step % 5 == 0 {
                let before = c.calls
                let f = await store.update(live: live, key: "k", view: view(zoom: zoom, half_m: halfSpan_m, lat: lat, lon: lon), active: moving)
                mapCalls += c.calls - before
                XCTAssertEqual(f.sent, c.calls - before)
            }
        }
        h.map = mapCalls
        return h
    }

    func testRequestsPerDrivingHourWithTheMapLayerOn() async {
        let before = await drive(mapOn: false, halfSpan_m: 0, rerouteEvery: 180)  // rerouting as it was (NAV-2: every 180 s)
        let alone = await drive(mapOn: false, halfSpan_m: 0, rerouteEvery: 50)    // NAV-23b: every 50 s, inside the tiles' 60 s max-age
        let follow = await drive(mapOn: true, halfSpan_m: 2500, rerouteEvery: 50)          // follow camera, z15, 2.5 km around the car
        let wide = await drive(mapOn: true, halfSpan_m: 14_000, zoom: 13, rerouteEvery: 50) // a wide view: 14 km around the car, z13
        let parked = await drive(mapOn: true, halfSpan_m: 2500, moving: false, rerouteEvery: 50)
        print("NAV23B_BUDGET rerouting every 180 s alone=\(before.reroute) | every 50 s alone=\(alone.reroute) | with map follow: reroute=\(follow.reroute) map=\(follow.map) total=\(follow.reroute + follow.map) | with map wide: reroute=\(wide.reroute) map=\(wide.map) total=\(wide.reroute + wide.map) | parked: reroute=\(parked.reroute) map=\(parked.map)")
        XCTAssertGreaterThan(before.reroute, 150)
        XCTAssertGreaterThan(alone.reroute, before.reroute)
        XCTAssertLessThanOrEqual(follow.map, TrafficMapPolicy().hourlyCap)
        XCTAssertLessThanOrEqual(wide.map, TrafficMapPolicy().hourlyCap)
        XCTAssertLessThanOrEqual(parked.reroute, 160, "a parked car: only the refreshes of its first 10 minutes")
        XCTAssertLessThanOrEqual(parked.map, 8)
    }
}
