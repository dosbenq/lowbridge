// Long trips from graph cells (docs/interfaces/graph_cells.md, "Long trips"; measurements in results/nav/NAV-1.md). The ordinary corridor loop holds every
// road of every cell a trip touches, which is gigabytes for a trip across the country. Here:
//   - the highway skeleton (CellSkeleton) says which highway cells a route no slower than the best one found can use;
//   - once there is a first route, only roads that can be on a route as fast are joined (CellBound), and every road close to the stops and the route.
// Roads left out can only make the rest look cheaper (fewer junction costs), so the loop is: route, take in full what the route touches, route again,
// until the bound holds and the route lies wholly on ground that was read in full.
import Foundation

#if !canImport(Darwin)
@inline(__always) func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T { try body() }  // Linux has no autorelease pools
#endif

public struct LongTripConfig {
    /// Trips at least this long (straight lines through the stops) go this way, when the router has a skeleton.
    public var fromKm = 100.0
    /// Roads up to this class are joined away from the stops in the first round (graph.md `road_class`: 3 is secondary).
    public var firstClass: UInt8 = 3
    /// Every road is kept within this distance of a stop.
    public var stopKm = 10.0
    /// Alternatives over the ordinary loop's length are looked for on highways that a trip this many times as long as the best can use.
    public var alternativeStretch = 1.15
    /// The most roads such a search may keep away from the best route.
    public var alternativeRoads = 1_500_000
    /// No alternatives when the cells they need are more than this together (half of the app's cache).
    public var alternativeBytes = 150_000_000
    /// For choosing the way of the first stretch: how much longer than its least time a highway that is no motorway takes, for its signals and towns.
    public var ordinaryHighway = 1.1
    /// The highway junctions this close to a stop count as reached straight from it (farther ones when there are none).
    public var reachKm = 15.0
    /// The most roads the bound may keep away from the stops and the route: the memory of a route grows with them (about 150 MB a million). Over it, the smallest
    /// classes go first, and the route, the best on the roads that are left, carries the warning `roads_left_out`. Only trips that avoid highways came near it.
    public var maxRoads = 3_500_000
    /// With only the highway level left (primary and up) still more roads than this: the trip is refused (`too_many_roads`) instead of using up the memory.
    public var mostRoads = 4_500_000
    public init() {}
}

extension CellRouter {
    func crowKm(_ stops: [Coordinate]) -> Double {
        var km = 0.0
        for (a, b) in zip(stops, stops.dropFirst()) {
            let (p, q) = (a.lat * .pi / 180, b.lat * .pi / 180), dl = (b.lon - a.lon) * .pi / 180
            let h = sin((q - p) / 2) * sin((q - p) / 2) + cos(p) * cos(q) * sin(dl / 2) * sin(dl / 2)
            km += 12742 * asin(min(1, h.squareRoot()))
        }
        return km
    }

    /// nil when this trip is not one for the long-trip loop: too short, no skeleton, or no highway between its stops.
    func routeLong(_ req: RouteRequest, _ long: LongTripConfig, cancel: CancelToken?) throws -> (response: RouteResponse, stats: CellRouteStats)? {
        let stops = [req.origin] + (req.waypoints ?? []) + [req.destination]
        guard let sk = skeleton, crowKm(stops) >= long.fromKm,
              let zl = store.index.levels["local"]?.zoom, let zh = store.index.levels["hw"]?.zoom, zl >= zh else { return nil }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let avoid = (tolls: req.options?.avoid_tolls ?? false, highways: req.options?.avoid_highways ?? false, ferries: req.options?.avoid_ferries ?? false)
        let floor = SearchFloor(intersectionParams, req)
        var trips: [CellSkeleton.Trip] = []
        for (a, b) in zip(stops, stops.dropFirst()) {
            guard let t = sk.trip(a, b, avoid: avoid, floor: floor, reachKm: long.reachKm) else { return nil }
            trips.append(t)
        }
        lastGraph = nil; lastEngine = nil; routedLocal = []; routedFull = nil; wideEngine = nil; wideGraph = nil
        store.resetCounters()
        store.holding = true
        planned = .init(bytesRead: 0, bytesWanted: 0)
        defer { store.holding = false }
        var stats = CellRouteStats()
        stats.hwLevel = "hw"
        let ends = stops.map { (lat: $0.lat, lon: $0.lon) }
        /// Highway time each leg may take. Grows to the time of the route found, so no highway a faster route could use stays out.
        /// A skeleton made from another version of the set has nearly the same highways: 5 % more time is allowed for what changed.
        let margin = sk.describes(store.index) ? 1.0 : 1.05
        var limit = trips.map { ($0.seconds * 1.02 + 300) * margin }
        func corridor() -> TileSet {
            var out = TileSet(zoom: zl)
            for (t, s) in zip(trips, limit) { out.tiles.formUnion(t.corridor(within: s, zoom: zl).tiles) }
            for p in ends { out.insert(around: p, km: 40) }
            return out
        }
        var filter = RoadFilter()
        filter.maxClass = long.firstClass
        filter.highway = corridor()
        for p in ends { filter.full.insert(around: p, km: long.stopKm) }
        var local = tilesNear(ends, zoom: zl, level: "local", config.end)
        for t in trips { for p in Self.densify(t.path.map { [$0.lon, $0.lat] }, step: 2) { local.insert(cellTile(lat: p.lat, lon: p.lon, zoom: zl)) } }
        local = local.filter { exists("local", $0) }
        var widened = 0, leftOut: UInt8?
        let away = Avoid(tolls: avoid.tolls, highways: avoid.highways, ferries: avoid.ferries)
        /// The longest time (ms, avoided roads at the search's price) of each leg that `filter.possible` was made for.
        var bounded = trips.map { _ in UInt64(0) }, tightened = false
        // The rounds plan the normal route. An easier one (Beginner, ND-6) is looked for once, on the roads the last round loaded: it can use no more
        // roads than the normal route needed, so it adds only its searches to the memory a plain request takes (results/nav/ND-6b.md).
        var plain = req
        if req.options?.calm == true { plain.options?.calm = nil; plain.options?.alternatives = nil }
        if req.options?.no_hard_lefts == true { plain.options?.no_hard_lefts = nil; plain.options?.alternatives = nil }
        for it in 0..<config.maxIterations {
            stats.iterations = it + 1
            if cancel?.isCancelled == true { throw RouteError(code: "cancelled", message: "the request was cancelled") }
            lastGraph = nil; lastEngine = nil  // the last round's roads go before this round's are read
            var hw = highwayCells(filter.highway!, zh)
            var made: (graph: Graph, stats: JoinStats)? = try joined(local: local, hw: hw, filter: filter, cancel: cancel)
            let js = made!.stats
            var g: Graph? = made!.graph
            made = nil  // `g` alone keeps the graph, so that it can go
            stats.joinSeconds += js.seconds
            stats.nodes = js.nodes; stats.edges = js.edges; stats.unknownRestrictions = js.unknownRestrictions
            stats.unresolvedRestrictions = js.unresolvedRestrictions; stats.droppedBorder = js.droppedBorder
            trace?("round \(it + 1): \(local.count) local and \(hw.count) hw cells, \(js.nodes) nodes, \(js.edges) edges joined")
            let r0 = DispatchTime.now().uptimeNanoseconds
            var engine: Engine? = Engine(graph: g!, intersectionParams: intersectionParams)
            engine!.partlyLoaded = js.partlyLoaded; engine!.towns = sk.towns
            var resp = engine!.route(plain, cancel: cancel)
            stats.routeSeconds += Double(DispatchTime.now().uptimeNanoseconds - r0) / 1e9
            trace?("round \(it + 1): \(resp.route.map { "\($0.duration_s) s" } ?? resp.error?.code ?? "")")
            if resp.error?.code == "cancelled" { throw RouteError(code: "cancelled", message: "the request was cancelled") }
            var done = false
            if resp.status == "ok", let route = resp.route {
                // all roads around the route, and every cell that ground or a side road of the route's junctions lies in
                var band = TileSet(zoom: filter.full.zoom)
                Self.surround(route, on: g!, with: &band)
                let tiles = filter.full.tiles.count, ids = route.edge_ids ?? [], on = Set(ids.map { UInt32(g!.source($0)) } + ids.map { UInt32(g!.target($0)) })
                filter.full.tiles.formUnion(band.tiles)
                let around = band.tiles.map { CellTile($0.x >> (band.zoom - zl), $0.y >> (band.zoom - zl)) } + js.frontier.filter { on.contains($0.node) }.map(\.tile)
                let new = Set(around).filter { exists("local", $0) }.subtracting(local)
                // what the search paid for each leg: its time, and what the search charges beyond the clock (SearchFloor.swift)
                let legs = route.legs?.map(\.duration_s) ?? [route.duration_s]
                let price = engine!.searchPriceMs(route, plain), known = legs.count == trips.count && price.count == trips.count
                let paid = trips.indices.map { UInt64(max(0, Int64(((known ? legs[$0] : route.duration_s) * 1000).rounded(.up)) + (known ? price[$0] : price.map { max($0, 0) }.reduce(0, +)))) }
                let floor = engine!.searchFloor(route, plain)
                let holds = filter.possible != nil && zip(paid, bounded).allSatisfy { $0 <= $1 }
                done = holds && new.isEmpty && filter.full.tiles.count == tiles
                trace?("round \(it + 1): \(new.count) new cells, \(filter.full.tiles.count - tiles) new full tiles, bound \(holds ? "holds" : "grows")")
                if !done {
                    local.formUnion(new)
                    if !holds || !new.isEmpty {
                        engine = nil; g = nil  // room for the times
                        release()
                        for i in paid.indices { bounded[i] = max(bounded[i], paid[i] + 10_000); limit[i] = max(limit[i], Double(bounded[i]) / 1000 * margin) }
                        filter.highway!.tiles.formUnion(corridor().tiles)
                        hw = highwayCells(filter.highway!, zh)
                        filter.possible = try possibleRoads(stops, &local, hw, &bounded, away, floor: floor, leftOut: &leftOut, tightened: &tightened, cancel: cancel)
                    }
                }
            } else {
                // nothing found on these roads: more of the highways, one more ring of cells and all their roads, a few times, then the engine's answer stands
                widened += 1
                if widened > 3 { done = true } else {
                    for i in limit.indices { limit[i] *= 1.15 }
                    filter.highway!.tiles.formUnion(corridor().tiles)
                    // every road, when that fits in memory
                    let all = local.reduce(0) { $0 + (store.index.row("local", $1.x, $1.y)?.edges ?? 0) }
                    filter.maxClass = all <= long.maxRoads ? 255 : 4; filter.possible = nil
                    for t in local { for dx in -1...1 { for dy in -1...1 where exists("local", CellTile(t.x + dx, t.y + dy)) && ends.contains(where: {
                        let c = cellTile(lat: $0.lat, lon: $0.lon, zoom: zl); return abs(c.x - t.x) <= widened + 1 && abs(c.y - t.y) <= widened + 1
                    }) { local.insert(CellTile(t.x + dx, t.y + dy)) } } }
                }
            }
            if !done { continue }
            lastGraph = g; lastEngine = engine
            if resp.status == "ok" { routedLocal = local; routedFull = filter.full; routedMs = bounded; routedFloor = resp.route.map { engine!.searchFloor($0, plain) } }
            if resp.status == "ok", engine!.wantsCalm(req) || engine!.wantsNoHardLefts(req) {
                let c0 = DispatchTime.now().uptimeNanoseconds
                // the calm search copies the road costs and searches again: room for that is asked of the phone first
                if !engine!.wantsCalm(req), let r = resp.route, engine!.unlitLefts(r).isEmpty {
                    engine!.leftsSkipped(&resp, req)  // no hard left to search around: says so
                } else if let free = availableMemory?(), free < Self.calmRoom(roads: js.edges) {
                    if engine!.wantsCalm(req) { engine!.calmSkipped(&resp, reason: "low_memory") }
                    if engine!.wantsNoHardLefts(req) { engine!.leftsSkipped(&resp, req) }
                } else {
                    let easier = engine!.route(req, cancel: cancel)
                    if easier.error?.code == "cancelled" { throw RouteError(code: "cancelled", message: "the request was cancelled") }
                    if easier.status == "ok" { resp = easier }
                }
                stats.routeSeconds += Double(DispatchTime.now().uptimeNanoseconds - c0) / 1e9
            }
            if let c = leftOut, resp.route != nil {
                resp.route!.warnings.append(Warning(code: "roads_left_out", message: "This trip has too many possible roads to compare them all. In the middle of it only \(c <= 3 ? "highways and other primary" : c == 4 ? "main" : "through") roads were compared, so a quicker way on smaller roads may exist."))
            }
            stats.localCells = local.count; stats.hwCells = hw.count
            stats.fetchedBytes = store.fetchedBytes; stats.fetchedFiles = store.fetchedFiles; stats.decodedBytes = store.decodedBytes
            stats.fetchSeconds = store.fetchSeconds; stats.decodeSeconds = store.decodeSeconds
            stats.loaded = Set(local.compactMap { store.index.row("local", $0.x, $0.y)?.key } + hw.compactMap { store.index.row("hw", $0.x, $0.y)?.key })
            stats.totalSeconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
            return (resp, stats)
        }
        throw RouteError(code: "not_converged", message: "the route kept needing more cells after \(config.maxIterations) rounds")
    }

    /// Free memory asked for before the easier-road search of a long trip: 100 bytes a road and 200 MB for the map and the rest of the app.
    static func calmRoom(roads: Int) -> Int { 200_000_000 + roads * 100 }

    /// Leaves out the alternatives that take more than `alternativeStretch` times as long as the best route: they were looked for on roads for that much time.
    func dropSlow(_ r: inout RouteResponse) -> Int {
        guard let all = r.routes, let best = all.first, let most = config.long?.alternativeStretch else { return 0 }
        r.routes = all.filter { $0.duration_s <= best.duration_s * most }
        return all.count - r.routes!.count
    }

    /// Alternatives of a trip `routeLong` planned: the ground it read in full, and of the other roads of its cells and of the highway level those that a trip up to
    /// `alternativeStretch` times as long can use. When these are more than `alternativeRoads`, the smallest classes go first, then the stretch is cut: the memory
    /// stays that of planning the trip. Junctions away from the best route miss their small roads, so an alternative's time is a little low.
    func longAlternatives(_ req: RouteRequest, _ stops: [Coordinate], cancel: CancelToken?) throws -> (response: RouteResponse, engine: Engine, stats: CellRouteStats)? {
        guard let sk = skeleton, let long = config.long, let full = routedFull, routedMs.count == stops.count - 1,
              let zl = store.index.levels["local"]?.zoom, let zh = store.index.levels["hw"]?.zoom else { return nil }
        let t0 = DispatchTime.now().uptimeNanoseconds, avoid = (tolls: req.options?.avoid_tolls ?? false, highways: req.options?.avoid_highways ?? false, ferries: req.options?.avoid_ferries ?? false)
        let away = Avoid(tolls: avoid.tolls, highways: avoid.highways, ferries: avoid.ferries), legs = Array(zip(stops, stops.dropFirst()))
        let floor = routedFloor ?? SearchFloor(intersectionParams, req)
        var tiles = TileSet(zoom: zl)
        for ((a, b), ms) in zip(legs, routedMs) {
            guard let t = sk.trip(a, b, avoid: avoid, floor: floor, reachKm: long.reachKm) else { return nil }
            tiles.tiles.formUnion(t.corridor(within: Double(ms) / 1000 * long.alternativeStretch, zoom: zl).tiles)
        }
        let hw = highwayCells(tiles, zh), local = routedLocal
        // They take about twice the memory of planning, and cells that the phone's cache has let go of would be downloaded again.
        let bytes = local.reduce(0) { $0 + (store.index.row("local", $1.x, $1.y)?.size ?? 0) } + hw.reduce(0) { $0 + (store.index.row("hw", $1.x, $1.y)?.size ?? 0) }
        guard bytes <= long.alternativeBytes else { trace?("alternatives: none, \(bytes / 1_000_000) MB of cells"); return nil }
        store.resetCounters()
        store.holding = true
        defer { store.holding = false }
        planned = .init(bytesRead: 0, bytesWanted: 0)
        /// The roads, by cell, for the widest stretch that fits. In a function of its own, so that the times are gone before the join.
        func roads() throws -> [String: [Bool]]? {
            let read = try files(local, hw, cancel), g = try BoundGraph(read, avoid: away, floor: floor, towns: sk.towns), most = min(long.alternativeRoads, roadBudget().want)
            var over = long.alternativeStretch - 1
            for _ in 0..<4 {
                if cancel?.isCancelled == true { throw RouteError(code: "cancelled", message: "the request was cancelled") }
                var keep = [Bool](repeating: false, count: g.tgt.count)
                for ((a, b), ms) in zip(legs, routedMs) { _ = g.mark(a, b, limit: ms + UInt64(Double(ms) * over), into: &keep, zoom: zl) { _ in false } }
                let left = try g.trim(&keep, read, to: most) { self.trace?($0) }.left
                trace?("alternatives: \(left) roads for \(Int(over * 100)) % more time")
                if left <= most { return Dictionary(uniqueKeysWithValues: g.cells.map { ("\($0.local ? "local" : "hw")/\($0.key.x)/\($0.key.y)", Array(keep[$0.edges])) }) }
                over /= 2
            }
            return nil
        }
        var filter = RoadFilter()
        filter.full = full
        guard let possible = try roads() else { return nil }
        filter.possible = possible
        release()
        var made: (graph: Graph, stats: JoinStats)? = try joined(local: local, hw: hw, filter: filter, cancel: cancel)
        let g = made!.graph, js = made!.stats
        made = nil
        let engine = Engine(graph: g, intersectionParams: intersectionParams)
        engine.partlyLoaded = js.partlyLoaded; engine.towns = sk.towns
        var resp = engine.route(req, cancel: cancel)
        if resp.error?.code == "cancelled" { throw RouteError(code: "cancelled", message: "the request was cancelled") }
        guard resp.route != nil else { return nil }
        _ = dropSlow(&resp)
        wideEngine = engine; wideGraph = g; wideThinned = true
        var st = CellRouteStats()
        st.localCells = local.count; st.hwCells = hw.count; st.hwLevel = "hw"; st.nodes = js.nodes; st.edges = js.edges; st.joinSeconds = js.seconds
        st.fetchedBytes = store.fetchedBytes; st.fetchedFiles = store.fetchedFiles
        st.totalSeconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
        return (resp, engine, st)
    }

    /// Hands memory that was let go back to the system, where memory is short.
    private func release() {
        #if canImport(Darwin)
        if store.scratchDirectory != nil { malloc_zone_pressure_relief(nil, 0) }
        #endif
    }

    private func highwayCells(_ s: TileSet, _ zoom: Int) -> Set<CellTile> {
        Set(s.tiles.map { CellTile($0.x >> (s.zoom - zoom), $0.y >> (s.zoom - zoom)) }).filter { exists("hw", $0) }
    }

    /// How many roads a trip may load in the middle, and how many at most before it is refused: the caps, or less when the phone has less memory to give.
    /// Joining and searching take up to 150 bytes a road (measured, results/nav/NAV-1c.md); 150 MB stay for the map and the rest of the app.
    func roadBudget() -> (want: Int, most: Int) {
        let want = config.long?.maxRoads ?? .max, most = max(want, config.long?.mostRoads ?? .max)
        guard let free = availableMemory?() else { return (want, most) }
        let fit = max(0, free - 150_000_000) / 150
        return (min(want, fit), min(most, fit))
    }

    /// The roads that can be on a route of at most `limit` ms a leg. Adds to `local` the cells such a route could pass through, until there are none.
    /// When these are a little over the road budget, `limit` is lowered once a trip: the first route found can be a good deal slower than the best. If the best on what is
    /// left is within the lower limit, no road was missed; if not, the next bound is made for its time.
    private func possibleRoads(_ stops: [Coordinate], _ local: inout Set<CellTile>, _ hw: Set<CellTile>, _ limit: inout [UInt64], _ away: Avoid, floor: SearchFloor, leftOut: inout UInt8?, tightened: inout Bool,
                               cancel: CancelToken?) throws -> [String: [Bool]] {
        while true {
            defer { release() }
            let read = try files(local, hw, cancel)
            let g = try BoundGraph(read, avoid: away, floor: floor, towns: skeleton?.towns)
            var keep = [Bool](repeating: false, count: g.tgt.count), more = Set<CellTile>()
            for (i, ab) in zip(stops, stops.dropFirst()).enumerated() {
                if cancel?.isCancelled == true { throw RouteError(code: "cancelled", message: "the request was cancelled") }
                more.formUnion(g.mark(ab.0, ab.1, limit: limit[i], into: &keep, zoom: store.index.levels["local"]!.zoom) { exists("local", $0) })
            }
            trace?("bound: \(keep.reduce(0) { $0 + ($1 ? 1 : 0) }) of \(keep.count) roads possible, \(more.count) more cells")
            let count = keep.reduce(0) { $0 + ($1 ? 1 : 0) }, budget = roadBudget(), most = budget.want
            if !more.isEmpty, count / 2 > most {  // far over the budget: small roads are left out in any case, so the bound need not be completed
                trace?("bound: over twice the budget, \(more.count) cells not read")
                more = []
            }
            if more.isEmpty, !tightened, count > most, count / 3 < most / 2 {
                tightened = true
                let legs = Array(zip(stops, stops.dropFirst())), least = legs.indices.map { g.least(legs[$0].0, legs[$0].1, limit: limit[$0]) ?? limit[$0] }
                for part in [2, 4, 8] as [UInt64] {
                    let lower = limit.indices.map { least[$0] + (limit[$0] - least[$0]) / part }
                    var some = [Bool](repeating: false, count: g.tgt.count)
                    for (i, ab) in legs.enumerated() { _ = g.mark(ab.0, ab.1, limit: lower[i], into: &some, zoom: store.index.levels["local"]!.zoom) { _ in false } }
                    let n = some.reduce(0) { $0 + ($1 ? 1 : 0) }
                    trace?("bound: \(n) roads possible with 1/\(part) of the time to spare")
                    if n <= most { keep = some; limit = lower; break }
                }
            }
            if more.isEmpty {
                let got = try g.trim(&keep, read, to: most) { self.trace?($0) }
                leftOut = got.class ?? leftOut
                if got.left > budget.most { throw RouteError(code: "too_many_roads", message: "\(got.left) roads could be on this trip") }
            }
            if more.isEmpty { return Dictionary(uniqueKeysWithValues: g.cells.map { ("\($0.local ? "local" : "hw")/\($0.key.x)/\($0.key.y)", Array(keep[$0.edges])) }) }
            local.formUnion(more)
        }
    }

    /// Adds the ground a route's cost depends on: the junctions it passes and the junction density around its roads, of every class since NAV-3
    /// (0.01 degree cells, TurnCosts.swift). Tiles at zoom 15 are 0.011 degrees wide, about 0.9 km.
    static func surround(_ route: Route, on g: Graph, with full: inout TileSet) {
        guard let ids = route.edge_ids else { full.insert(densify(route.geometry.coordinates, step: 0.25), ring: 2); return }
        for e in ids { full.insert(densify(g.shape(e).map { [$0.lon, $0.lat] }, step: 0.25), ring: 2) }
    }

    /// Fetches the cells and joins what `filter` keeps of them.
    private func joined(local: Set<CellTile>, hw: Set<CellTile>, filter: RoadFilter, cancel: CancelToken?) throws -> (graph: Graph, stats: JoinStats) {
        let r = try CellJoin.join(try files(local, hw, cancel), scratch: store.scratchDirectory, filter: filter)
        release()
        return r
    }

    private func files(_ local: Set<CellTile>, _ hw: Set<CellTile>, _ cancel: CancelToken?) throws -> [CellFile] {
        let all = local.sorted().map { (level: "local", tile: $0) } + hw.sorted().map { (level: "hw", tile: $0) }
        let before = planned, tell = progress
        let files = try store.cells(all, batch: 12, cancel: cancel) { read, wanted in
            self.planned = CellPlanProgress(bytesRead: before.bytesRead + read, bytesWanted: before.bytesRead + wanted)
            tell?(self.planned)
        }
        trace?("cells read")
        if files.isEmpty { throw RouteError(code: "no_cells", message: "no cells for this trip") }
        #if canImport(Darwin)
        if store.scratchDirectory != nil { malloc_zone_pressure_relief(nil, 0) }
        #endif
        return files
    }
}
