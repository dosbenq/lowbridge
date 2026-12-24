import Foundation
import XCTest
@testable import LowbridgeEngine

/// Long trips (CellLongTrip.swift, CellThin.swift, CellSkeleton.swift) on the Durham cells, with the distances scaled down to the fixture.
/// The gate on real long trips is results/nav/NAV-1.md.
final class CellLongTripTests: XCTestCase {
    func store() throws -> CellStore { try CellStore(root: CellTests.root) }

    func router(_ s: CellStore) throws -> CellRouter {
        var cfg = CorridorConfig(parsing: "hw,end1,pop,long1")
        cfg.long!.stopKm = 0.3
        let r = CellRouter(store: s, config: cfg)
        r.skeleton = try CellSkeleton(cells: s)
        return r
    }

    func same(_ a: RouteResponse, _ b: RouteResponse, _ what: String) {
        XCTAssertEqual(a.status, b.status, what)
        guard let x = a.route, let y = b.route else { return }
        XCTAssertEqual(x.duration_s, y.duration_s, accuracy: 1e-9, what)
        XCTAssertEqual(x.geometry.coordinates, y.geometry.coordinates, what)
        XCTAssertEqual(x.maneuvers.map { "\($0.type) \($0.instruction) \($0.lane_guidance?.lanes.count ?? -1)" }, y.maneuvers.map { "\($0.type) \($0.instruction) \($0.lane_guidance?.lanes.count ?? -1)" }, what)
        XCTAssertEqual(x.road_features?.count, y.road_features?.count, what)
        XCTAssertEqual(x.speed_limits?.count, y.speed_limits?.count, what)
    }

    func testAThinnedGraphRoutesLikeTheWholeOneOnFewerRoads() throws {
        let r = try router(try store())
        var thinned = 0, long = 0
        for (i, req) in CellTests.trips.enumerated() where r.crowKm([req.origin, req.destination]) >= 3 {
            let w = CellTests.whole.route(req), (resp, st) = try r.route(req)
            long += 1
            let all = r.routedLocal.reduce(0) { $0 + (r.store.index.row("local", $1.x, $1.y)?.edges ?? 0) }
            if st.edges < all { thinned += 1 }
            same(w, resp, "trip \(i)")
        }
        XCTAssertGreaterThan(long, 10)
        XCTAssertGreaterThan(thinned, long / 2, "on the shortest trips the ground around the route is all there is")
    }

    /// The bound itself: no road of the whole graph's route is ever ruled out, at the time of that route.
    func testTheBoundKeepsEveryRoadOfTheBestRoute() throws {
        let s = try store(), files = s.index.allRows.filter { $0.level != "mid" }.sorted { $0.key < $1.key }.map { try! s.cell($0.level, $0.x, $0.y)! }
        let car = try BoundGraph(files, avoid: Avoid(), floor: SearchFloor()), truck = try BoundGraph(files, avoid: Avoid(), floor: SearchFloor(hgv: true))
        XCTAssertTrue(car.frontier.isEmpty, "every local cell is loaded")
        var way: [UInt64] = []
        for c in car.cells { way += try s.cell(c.local ? "local" : "hw", c.key.x, c.key.y)!.array("e_way", as: UInt64.self) }
        var some = 0
        for (i, req) in CellTests.trips.enumerated() {
            guard let r = CellTests.whole.route(req).route, let ids = r.edge_ids else { continue }
            let g = req.vehicle?.hgv == true ? truck : car
            var keep = [Bool](repeating: false, count: g.tgt.count)
            let more = g.mark(req.origin, req.destination, limit: UInt64(Int64(r.duration_s * 1000) + CellTests.whole.searchPriceMs(r, req)[0]) + 1, into: &keep, zoom: 13) { _ in true }
            XCTAssertTrue(more.isEmpty)
            let kept = Set(keep.indices.filter { keep[$0] }.map { way[$0] })
            // the first and last road are driven in part, so their whole time does not count against the route's
            for e in ids.dropFirst().dropLast() { XCTAssertTrue(kept.contains(CellTests.whole.graph.wayId(e)), "trip \(i)") }
            if kept.count < Set(way).count / 2 { some += 1 }
        }
        XCTAssertGreaterThan(some, 0, "and on some trips it rules out most roads")
    }

    /// No road costs the search less than its floor: cars at any hour, trucks, avoided roads, live traffic.
    func testTheSearchNeverChargesLessThanTheFloor() throws {
        let e = CellTests.whole, g = e.graph
        for hgv in [false, true] { for dep in [nil, "2027-01-13T03:00:00-05:00", "2027-01-13T17:00:00-05:00"] as [String?] { for live in [false, true] {
            var req = CellTests.trips[0]
            req.vehicle = hgv ? Vehicle(height_m: 4, weight_kg: 20000, hgv: true) : nil; req.departure_time = dep
            req.traffic = live ? TrafficOverlay(edges: stride(from: 0, to: g.edgeCount, by: 2).map { [$0, 100] }, age_s: 0) : nil
            let (d, _, cm) = try e.checkedOptions(req, at: nil), o = try e.searchSetup(req, RequestContext(cancel: nil), departure: d, cm: cm, at: nil).o
            let w = (o.searchCosts ?? o.costs)!.wt, f = e.searchFloor(CellTests.whole.route(CellTests.trips[0]).route!, req), m = e.intersections
            var under = 0
            for x in 0..<g.edgeCount {
                let least = f.weight(g.weightMs(x), roadClass: g.roadClass(x), flags: g.flags(x), town: m.density(x) >= m.params.urban_junctions_per_km2) + f.preference(lengthDm: UInt32(g.lengthM(x) * 10), roadClass: g.roadClass(x), flags: g.flags(x))
                if least > w[x] + 1 { under += 1 }  // rounding
            }
            XCTAssertEqual(under, 0, "hgv \(hgv), \(dep ?? "midday"), live \(live)")
        } } }
    }

    /// The price of a trip with stops is split over its legs, and never adds up to less than the legs routed one by one.
    func testEachLegKnowsWhatTheSearchChargedIt() throws {
        let e = CellTests.whole, a = CellTests.trips.filter { $0.vehicle == nil && e.route($0).route != nil }
        var checked = 0
        for (x, y) in zip(a, a.dropFirst()).prefix(12) {
            var trip = RouteRequest(origin: x.origin, destination: y.destination); trip.waypoints = [x.destination]
            guard let r = e.route(trip).route, r.legs?.count == 2 else { continue }
            let price = e.searchPriceMs(r, trip)
            for (i, req) in [RouteRequest(origin: x.origin, destination: x.destination), RouteRequest(origin: x.destination, destination: y.destination)].enumerated() {
                guard let one = e.route(req).route, abs(one.distance_m - r.legs![i].distance_m) < 1 else { continue }
                if one.edge_ids == Array(r.edge_ids![r.legs![i].edges!]) { XCTAssertEqual(price[i], e.searchPriceMs(one, req)[0]); checked += 1 }
            }
        }
        XCTAssertGreaterThan(checked, 8)
    }

    /// Stops at the evening peak, by car and by truck: from cells as on the whole graph.
    func testTripsWithStopsThroughTheLongLoop() throws {
        let r = try router(try store()), a = CellTests.trips.filter { $0.vehicle == nil && CellTests.whole.route($0).route != nil }
        var n = 0
        for (i, (x, y)) in zip(a, a.dropFirst()).prefix(10).enumerated() {
            var trip = RouteRequest(origin: x.origin, destination: y.destination)
            trip.waypoints = [x.destination]; trip.departure_time = "2027-01-13T16:30:00-05:00"
            if i % 2 == 1 { trip.vehicle = Vehicle(height_m: 4, weight_kg: 20000, hgv: true) }
            guard r.crowKm([trip.origin, x.destination, trip.destination]) >= 3 else { continue }
            same(CellTests.whole.route(trip), try r.route(trip).response, "trip \(i)"); n += 1
        }
        XCTAssertGreaterThan(n, 5)
    }

    /// A road that bulges out past the outermost junction used to crash the snap index (Milwaukee ferry trips).
    func testSnapGridTakesPointsOutsideTheJunctions() {
        let s = CellTests.whole.snapIndex, all = 0..<(s.rows * s.cols)
        for p in [(s.minLat - 1, s.minLon - 1), (s.minLat + 10, s.minLon + 10), (s.minLat - 1, s.minLon + 10)] as [LL] {
            XCTAssertTrue(all.contains(SnapIndex.key(p, s.minLat, s.minLon, s.rows, s.cols)))
            _ = s.near(p)
        }
        XCTAssertEqual(CellTests.whole.route(RouteRequest(origin: Coordinate(lat: 40, lon: -90), destination: CellTests.trips[0].destination)).status, "error")
    }

    func testThinningKeepsWholeRowsForTheRoadsItKeeps() throws {
        let s = try store(), row = s.index.allRows.filter { $0.level == "local" }.max { $0.edges < $1.edges }!
        let c = try XCTUnwrap(try s.cell("local", row.x, row.y))
        var f = RoadFilter()
        f.maxClass = 4
        let (g, st) = try CellJoin.join([c], scratch: nil, filter: f), (whole, _) = try CellJoin.join([c])
        XCTAssertGreaterThan(st.edges, 0); XCTAssertLessThan(g.edgeCount, whole.edgeCount)
        func key(_ g: Graph, _ e: Int) -> String { "\(g.wayId(e)) \(g.nodeOsmId(g.source(e))!) \(g.nodeOsmId(g.target(e))!) \(g.lengthM(e))" }
        var of: [String: Int] = [:]
        for e in 0..<whole.edgeCount { of[key(whole, e)] = e }
        XCTAssertEqual(g.edgeCount, (0..<whole.edgeCount).filter { whole.roadClass($0) <= 4 || whole.flags($0) & EdgeFlag.ferry != 0 }.count)
        for e in 0..<g.edgeCount {
            let w = try XCTUnwrap(of[key(g, e)])
            XCTAssertEqual(g.roadClass(e), whole.roadClass(w)); XCTAssertEqual(g.weightMs(e), whole.weightMs(w)); XCTAssertEqual(g.flags(e), whole.flags(w))
            XCTAssertEqual(g.shape(e).map(\.lat), whole.shape(w).map(\.lat)); XCTAssertEqual(g.shape(e).map(\.lon), whole.shape(w).map(\.lon))
            XCTAssertTrue(g.label(e) == whole.label(w)); XCTAssertTrue(g.signs(e) == whole.signs(w)); XCTAssertEqual(g.turnLanes(e), whole.turnLanes(w))
            XCTAssertEqual(g.features(e).map(\.detail), whole.features(w).map(\.detail)); XCTAssertEqual(g.features(e).map(\.frac), whole.features(w).map(\.frac))
        }
        // with the whole tile in the full zone nothing is left out
        f.full.tiles = Set((0..<4).flatMap { dx in (0..<4).map { CellTile(4 * row.x + dx, 4 * row.y + $0) } })
        XCTAssertEqual(try CellJoin.join([c], scratch: nil, filter: f).graph.edgeCount, whole.edgeCount)
    }

    func testTheSkeletonReadsBackAndBoundsTheTrip() throws {
        let s = try store(), sk = try CellSkeleton(cells: s), back = try CellSkeleton(data: sk.encoded())
        XCTAssertGreaterThan(sk.edgeCount, 50)
        XCTAssertLessThan(sk.nodeCount, s.index.allRows.filter { $0.level == "hw" }.reduce(0) { $0 + $1.nodes } / 2)
        XCTAssertTrue(back.describes(s.index))
        XCTAssertEqual(back.tgt, sk.tgt); XCTAssertEqual(back.ds, sk.ds); XCTAssertEqual(back.bits, sk.bits); XCTAssertEqual(back.first, sk.first)
        XCTAssertThrowsError(try CellSkeleton(data: sk.encoded().dropLast(5)))
        XCTAssertThrowsError(try CellSkeleton(data: Data("nothing".utf8)))
        for req in CellTests.trips.prefix(20) {
            guard let route = CellTests.whole.route(req).route, let t = back.trip(req.origin, req.destination) else { continue }
            XCTAssertLessThan(t.seconds, route.duration_s, "never more than the real drive")
            XCTAssertEqual(t.corridor(within: t.seconds - 1, zoom: 13).tiles.count, 0, "no highway makes the trip faster than the least time")
            let some = t.corridor(within: t.seconds + 300, zoom: 13).tiles, more = t.corridor(within: t.seconds + 1200, zoom: 13).tiles
            XCTAssertTrue(some.isSubset(of: more)); XCTAssertGreaterThan(more.count, 0)
        }
    }

    func testShortTripsAndARouterWithoutASkeletonUseTheOrdinaryLoop() throws {
        let r = try router(try store()), req = CellTests.trips[0]
        r.config.long!.fromKm = 1000
        XCTAssertNil(try r.routeLong(req, r.config.long!, cancel: nil))
        r.config.long!.fromKm = 0
        r.skeleton = nil
        XCTAssertNil(try r.routeLong(req, r.config.long!, cancel: nil))
        same(CellTests.whole.route(req), try r.route(req).response, "without a skeleton")
    }

    func testTheLengthLimitHoldsOnlyForTripsTheLongLoopDoesNotTake() throws {
        let r = try router(try store())
        let req = try XCTUnwrap(CellTests.trips.first { r.crowKm([$0.origin, $0.destination]) >= 4 })
        r.maxTripKm = 2
        same(CellTests.whole.route(req), try r.route(req).response, "the long-trip loop takes it")
        XCTAssertNoThrow(try r.reroute(req))
        r.config.long!.fromKm = 1000  // declined: the ordinary loop would hold every road
        XCTAssertThrowsError(try r.route(req)) { XCTAssertEqual(($0 as? RouteError)?.code, "trip_too_long") }
        XCTAssertNotNil(try r.reroute(req), "the refusal left the loaded roads in place")
    }

    func testARerouteBesideALongRouteUsesTheLoadedRoads() throws {
        let r = try router(try store())
        let req = try XCTUnwrap(CellTests.trips.first { r.crowKm([$0.origin, $0.destination]) >= 4 })
        let first = try r.route(req).response
        XCTAssertNotNil(r.routedFull)
        same(first, try XCTUnwrap(try r.reroute(req)).response, "same request")
        // far from the route the side streets were left out, so the loaded roads do not answer
        var away = req
        let t = try XCTUnwrap(r.routedLocal.first { t in !r.routedFull!.tiles.contains(CellTile(4 * t.x, 4 * t.y)) })
        let n = Double(1 << 13)
        away.origin = Coordinate(lat: atan(sinh(.pi * (1 - 2 * (Double(t.y) + 0.125) / n))) * 180 / .pi, lon: (Double(t.x) + 0.125) / n * 360 - 180)
        XCTAssertNil(try r.reroute(away))
    }

    /// Alternatives and live traffic (NAV-2) after a long trip: the loaded roads answer only where they were read in full, the wide join is whole
    /// again, and it is not made for a trip whose cells would not fit in memory.
    func testLoadedRoadsAndTheWideJoinAfterALongTrip() throws {
        let r = try router(try store())
        let req = try XCTUnwrap(CellTests.trips.first { r.crowKm([$0.origin, $0.destination]) >= 4 })
        r.maxTripKm = 2
        let first = try r.route(req).response
        XCTAssertNotNil(r.routedFull)
        same(first, try XCTUnwrap(try r.routeLoaded(req)).response, "on the thinned roads, over the ordinary limit")
        r.config.long!.alternativeBytes = 1000
        XCTAssertNil(try r.routeWithAlternatives(req), "too much to load")
        XCTAssertNotNil(r.lastEngine)
        r.config.long!.alternativeBytes = .max
        // over the limit the wide join keeps to roads within the budget, and the ground read in full stays what it was
        let main = try XCTUnwrap(try r.routeWithAlternatives(req))
        XCTAssertEqual(try XCTUnwrap(main.response.route).duration_s, try XCTUnwrap(first.route).duration_s, accuracy: 30)
        XCTAssertLessThan(main.stats.edges, r.routedLocal.reduce(0) { $0 + (r.store.index.row("local", $1.x, $1.y)?.edges ?? 0) })
        XCTAssertTrue(r.commitWide(main.engine)); XCTAssertNotNil(r.routedFull)
        _ = try r.route(req)
        var alts = req
        alts.options = alts.options ?? RouteOptions(); alts.options!.alternatives = 3
        let got = try XCTUnwrap(try r.routeLoaded(alts))
        for a in got.response.routes ?? [] { for p in CellRouter.densify(a.geometry.coordinates, step: 0.25) { XCTAssertTrue(r.routedFull!.contains(lat: p.lat, lon: p.lon)) } }
        r.maxTripKm = nil
        _ = try r.route(req)
        let wide = try XCTUnwrap(try r.routeWithAlternatives(req))
        XCTAssertEqual(try XCTUnwrap(wide.response.route).duration_s, try XCTUnwrap(first.route).duration_s, accuracy: 1e-9)
        XCTAssertTrue(r.commitWide(wide.engine))
        XCTAssertNil(r.routedFull)
        XCTAssertNotNil(try r.routeLoaded(req))
        _ = try r.route(req)
        XCTAssertNil(r.wideEngine, "a new trip lets go of the wide join")
    }

    /// Over the road budget the smallest classes go first, and there is still a route.
    func testTheRoadBudgetHolds() throws {
        let s = try store(), files = s.index.allRows.filter { $0.level != "mid" }.sorted { $0.key < $1.key }.map { try! s.cell($0.level, $0.x, $0.y)! }
        let g = try BoundGraph(files, avoid: Avoid(), floor: SearchFloor(plain: true))
        var keep = [Bool](repeating: true, count: g.tgt.count), rc: [UInt8] = []
        for c in g.cells { rc += try s.cell(c.local ? "local" : "hw", c.key.x, c.key.y)!.array("e_rc", as: UInt8.self) }
        try g.trim(&keep, files, to: keep.count) { _ in }
        XCTAssertFalse(keep.contains(false), "within the budget nothing goes")
        let most = rc.filter { $0 <= 4 || $0 == 255 }.count
        try g.trim(&keep, files, to: most) { _ in }
        for e in keep.indices { XCTAssertEqual(keep[e], rc[e] <= 4 || rc[e] == 255) }
        let r = try router(s), req = try XCTUnwrap(CellTests.trips.first { r.crowKm([$0.origin, $0.destination]) >= 4 })
        XCTAssertFalse(try XCTUnwrap(try r.route(req).response.route).warnings.contains { $0.code == "roads_left_out" })
        // over the budget the route says what it was planned on; with too many main roads alone the trip is refused, not planned at any price
        let main = rc.filter { $0 <= 2 || $0 == 255 }.count
        r.config.long!.maxRoads = 1; r.config.long!.mostRoads = main
        XCTAssertTrue(try XCTUnwrap(try r.route(req).response.route).warnings.contains { $0.code == "roads_left_out" })
        r.config.long!.mostRoads = 0
        XCTAssertThrowsError(try r.route(req)) { XCTAssertEqual(($0 as? RouteError)?.code, "too_many_roads") }
    }

    /// Where the phone has little memory to give, a long trip loads fewer roads, says so, and is refused before it is too much.
    func testTheRoadBudgetFollowsTheMemory() throws {
        let r = try router(try store()), req = try XCTUnwrap(CellTests.trips.first { r.crowKm([$0.origin, $0.destination]) >= 4 })
        r.config.long!.maxRoads = 3_500_000; r.config.long!.mostRoads = 4_500_000
        func budget(_ free: Int?) -> [Int] { r.availableMemory = { free }; let b = r.roadBudget(); return [b.want, b.most] }
        XCTAssertEqual(budget(nil), [3_500_000, 4_500_000]); XCTAssertEqual(budget(3_000_000_000), [3_500_000, 4_500_000], "an iPhone 15 Pro")
        XCTAssertEqual(budget(750_000_000), [3_500_000, 4_000_000]); XCTAssertEqual(budget(450_000_000), [2_000_000, 2_000_000]); XCTAssertEqual(budget(100_000_000), [0, 0])
        XCTAssertFalse(try XCTUnwrap(try { r.availableMemory = { 450_000_000 }; return try r.route(req).response.route }()).warnings.contains { $0.code == "roads_left_out" })
        r.availableMemory = { 100_000_000 }
        XCTAssertThrowsError(try r.route(req)) { XCTAssertEqual(($0 as? RouteError)?.code, "too_many_roads") }
    }

    /// Beginner (ND-6b): a long calm request plans the normal route on the roads a plain one loads, then looks for an easier one on them; with little memory it does not.
    func testALongCalmRequestLoadsNoMoreRoadsThanAPlainOne() throws {
        let r = try router(try store())
        var checked = 0
        for var req in CellTests.trips where r.crowKm([req.origin, req.destination]) >= 4 && req.vehicle?.hgv != true && (req.waypoints ?? []).isEmpty {
            req.options?.alternatives = nil
            let plain = try r.route(req)
            guard let p = plain.response.route else { continue }
            var ask = req
            if ask.options == nil { ask.options = RouteOptions() }
            ask.options!.calm = true
            let calm = try r.route(ask)
            XCTAssertEqual(calm.stats.edges, plain.stats.edges)
            XCTAssertEqual(calm.stats.localCells, plain.stats.localCells)
            let fastest = try XCTUnwrap(calm.response.routes?.last)
            XCTAssertEqual(fastest.geometry.coordinates, p.geometry.coordinates)
            XCTAssertEqual(fastest.duration_s, p.duration_s)
            XCTAssertNotNil(calm.response.route?.tradeoff)
            r.availableMemory = { 170_000_000 }  // enough for the fixture's roads, not for a second search
            let short = try r.route(ask)
            XCTAssertEqual(short.response.route?.tradeoff?.reason, "low_memory")
            XCTAssertEqual(short.response.route?.geometry.coordinates, p.geometry.coordinates)
            r.availableMemory = nil
            checked += 1
            if checked == 5 { break }
        }
        XCTAssertGreaterThan(checked, 0)
    }

    /// A long trip gives a first stretch from few cells: it starts like the whole route, ends on the way, and leaves the loaded roads alone.
    func testTheFirstStretchStartsLikeTheWholeRoute() throws {
        let r = try router(try store())
        r.config.long!.reachKm = 1  // the fixture is 17 km wide
        var found = 0, alike = 0
        for (i, req) in CellTests.trips.enumerated() where r.crowKm([req.origin, req.destination]) >= 6 {
            guard let f = try r.firstStretch(req, km: 2, fromKm: 5), let s = f.response.route, let whole = CellTests.whole.route(req).route else { continue }
            found += 1
            XCTAssertNil(r.lastEngine, "trip \(i)")
            XCTAssertLessThan(s.distance_m, whole.distance_m, "trip \(i)")
            XCTAssertEqual(s.maneuvers.last?.instruction, FirstStretch.handoverText)
            XCTAssertGreaterThan(f.restSeconds, 0); XCTAssertGreaterThan(f.rest.count, 1)
            XCTAssertTrue(f.engine.graph.edgeCount > 0 && s.edge_ids?.isEmpty == false)
            let on = Set(whole.geometry.coordinates.map { "\($0)" })
            if s.geometry.coordinates.prefix(5).dropFirst().allSatisfy({ on.contains("\($0)") }) { alike += 1 }
        }
        XCTAssertGreaterThan(found, 3); XCTAssertGreaterThan(alike, found / 2)
        r.skeleton = nil
        XCTAssertNil(try r.firstStretch(CellTests.trips[0], km: 2, fromKm: 0))
    }

    /// Cells come in the order asked for, a few ahead of their use, each announced once; progress ends at the whole.
    func testCellsAreFetchedAheadInBatches() throws {
        final class Spy: CellFetcher, @unchecked Sendable {
            let files = FileCellFetcher(root: CellTests.root), lock = NSLock()
            var announced: [[String]] = [], fail = false
            func fetch(_ path: String) throws -> Data { try files.fetch(path) }
            func prefetch(_ paths: [String], cancel: CancelToken?) throws { try lock.withLock { announced.append(paths); if fail && announced.count == 2 { throw CellError.io("offline") } } }
        }
        let spy = Spy(), s = try CellStore(fetcher: spy)
        let want = s.index.allRows.filter { $0.level == "local" }.sorted { $0.key < $1.key }.map { (level: "local", tile: CellTile($0.x, $0.y)) }
        var seen: [(Int, Int)] = []
        let got = try s.cells(want, batch: 5, cancel: nil) { seen.append(($0, $1)) }
        XCTAssertEqual(got.map { CellTile($0.x, $0.y) }, want.map(\.tile))
        XCTAssertEqual(spy.announced.flatMap { $0 }.count, want.count); XCTAssertEqual(Set(spy.announced.flatMap { $0 }).count, want.count)
        XCTAssertEqual(seen.first?.0, 0); XCTAssertEqual(seen.last?.0, seen.last?.1); XCTAssertEqual(seen.map(\.0), seen.map(\.0).sorted())
        seen = []; spy.announced = []
        _ = try s.cells(want, batch: 5, cancel: nil) { seen.append(($0, $1)) }
        XCTAssertTrue(seen.isEmpty && spy.announced.isEmpty, "nothing to read the second time")
        s.clearCache(); spy.fail = true
        XCTAssertThrowsError(try s.cells(want, batch: 5, cancel: nil, progress: nil)) { XCTAssertEqual($0 as? CellError, .io("offline")) }
    }

    /// A node that lost a road to the thinning is not taken for a dead end (NAV-18's closed-in ends).
    func testThinnedJoinsSayWhichNodesLostARoad() throws {
        let s = try store(), row = s.index.allRows.filter { $0.level == "local" }.max { $0.edges < $1.edges }!, c = try XCTUnwrap(try s.cell("local", row.x, row.y))
        var f = RoadFilter(); f.maxClass = 4
        let (g, st) = try CellJoin.join([c], scratch: nil, filter: f), (whole, all) = try CellJoin.join([c])
        XCTAssertTrue(all.cutNodes.isEmpty)
        var degree: [UInt64: Int] = [:]
        for u in 0..<whole.nodeCount { degree[whole.nodeOsmId(u)!, default: 0] += whole.outEdges(u).count }
        var lost = 0
        for u in 0..<g.nodeCount where g.outEdges(u).count < degree[g.nodeOsmId(u)!]! { lost += 1; XCTAssertTrue(st.partlyLoaded.contains(u)) }
        XCTAssertGreaterThan(lost, 0)
    }

    /// The distance to the route is measured at the point's own latitude: 30 km is 30 km at both ends of Miami to Seattle.
    func testNearnessDoesNotDependOnWhereTheRouteStarts() {
        let miami = (lat: 25.76, lon: -80.19), seattle = (lat: 47.61, lon: -122.33)
        for pts in [[miami, seattle], [seattle, miami]] {
            let near = Near(pts, km: 30)
            for p in [miami, seattle] {
                let deg = 1 / (111.32 * cos(p.lat * .pi / 180))
                XCTAssertTrue(near.contains(p.lat, p.lon + 28 * deg)); XCTAssertTrue(near.contains(p.lat, p.lon - 28 * deg))
                XCTAssertFalse(near.contains(p.lat, p.lon + 32 * deg)); XCTAssertFalse(near.contains(p.lat + 32 / 110.574, p.lon))
            }
        }
    }
}

#if canImport(Compression)
/// The committed skeleton of the US set (MapAssets/us-highways.lbsk.xz), as the app reads it.
final class USHighwaySkeletonTests: XCTestCase {
    static let sk = try! CellSkeleton(data: Data(contentsOf: CellTests.dir.appending(path: "../../../../../app/Lowbridge/Lowbridge/MapAssets/us-highways.lbsk.xz").standardized))
    static func p(_ lat: Double, _ lon: Double) -> Coordinate { Coordinate(lat: lat, lon: lon) }
    let seattle = p(47.6062, -122.3321), miami = p(25.7617, -80.1918), newYork = p(40.7580, -73.9855), la = p(34.0522, -118.2437)

    func testItIsForTheSetTheAppReads() {
        XCTAssertEqual(Self.sk.graphNodes, CellConnectivityTests.table.nodes)
        XCTAssertEqual(Self.sk.graphEdges, CellConnectivityTests.table.edges)
    }

    /// The least highway time is just under the time of the routes in results/nav/NAV-1.md.
    func testLeastTimesOfTwoKnownTrips() throws {
        for (a, b, s) in [(seattle, miami, 169024.7), (newYork, la, 143084.2)] {
            let t = try XCTUnwrap(Self.sk.trip(a, b))
            XCTAssertLessThan(t.seconds, s); XCTAssertGreaterThan(t.seconds, 0.97 * s)
        }
    }

    /// The way has to go all the way: San Francisco to Chicago has links that take 0.0 s.
    func testTheWayReachesTheOtherEnd() throws {
        let sf = Self.p(37.7749, -122.4194), chicago = Self.p(41.8781, -87.6298)
        for (a, b) in [(sf, chicago), (chicago, sf), (seattle, miami), (newYork, la)] {
            let t = try XCTUnwrap(Self.sk.trip(a, b)), way = t.nodes.map { Self.sk.point($0) }
            XCTAssertLessThan(CellSkeleton.km((a.lat, a.lon), way[0]), 16); XCTAssertLessThan(CellSkeleton.km((b.lat, b.lon), way[way.count - 1]), 16)
        }
    }

    func testNoHighwayToHawaii() { XCTAssertNil(Self.sk.trip(Self.p(21.3069, -157.8583), la)) }
}
#endif
