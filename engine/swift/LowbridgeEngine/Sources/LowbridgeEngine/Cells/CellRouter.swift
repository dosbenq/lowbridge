// The corridor loop (docs/interfaces/graph_cells.md, "Stitching"): fetch the cells a trip needs, join them, route with the engine,
// fetch what the route needs that is not loaded yet, and route again until the route stays inside what is loaded.
import Foundation

public struct CellTile: Hashable, Comparable {
    public var x: Int, y: Int
    public init(_ x: Int, _ y: Int) { self.x = x; self.y = y }
    public static func < (a: CellTile, b: CellTile) -> Bool { (a.x, a.y) < (b.x, b.y) }
}

/// Web Mercator (slippy map) tile of WGS84 degrees at `zoom`, as the cell builder computes it.
public func cellTile(lat: Double, lon: Double, zoom: Int) -> CellTile {
    let n = Double(1 << zoom)
    let x = floor((lon + 180) / 360 * n)
    let y = floor((1 - asinh(tan(lat * .pi / 180)) / .pi) / 2 * n)
    return CellTile(Int(min(max(x, 0), n - 1)), Int(min(max(y, 0), n - 1)))
}

public struct CorridorConfig {
    /// `ring(n)`: the cells the route crosses and n rings around them. `km(d)`: the cells within d km of the route line. `border(d)`: the cells
    /// that a border edge names (a road leaving a loaded cell) when the edge starts within d km of the route.
    /// `pop(d)`: the cells behind the border edges that the route search itself popped, counting only edges that start within d km of
    /// the route it found (no limit when d is infinite).
    public enum Reach { case ring(Int), km(Double), border(Double), pop(Double) }
    /// How far to load around the start and the end, and around the route.
    public var end: Reach = .km(4), route: Reach = .km(3)
    /// Highway level: "hw", "mid", or "auto" (mid for a straight line under `hwSwitchKm`).
    public var hw = "auto", hwSwitchKm = 100.0, margin = 0.25
    public var maxIterations = 40
    /// How the `hw` cells of a very long trip are chosen. nil: every cell in the box around the two ends. A distance: when the box has more
    /// than `hwBoxSmall` cells, only the box's cells within that many km of the straight line at first, then the box's cells within that
    /// distance of the route found and those behind highway border edges the search reached that close to it, until nothing is added.
    /// This is a heuristic: a narrow corridor misses faster ways round (results in the PR that added it). The whole box is loaded at once when the corridor has no route, or the route has a ferry or is over
    /// `hwBoxDetour` times the straight line.
    public var hwCorridorKm: Double?
    public var hwBoxDetour = 1.3, hwBoxSmall = 8
    /// Trips long enough for it are routed on a thinned graph (CellLongTrip.swift), when the router has a `skeleton`. nil: never.
    public var long: LongTripConfig?
    public init() {}

    /// `auto,end4,buf3` / `hw,1,1` (rings) / `mid,ring2`: the same spelling as scripts/ww/cells_v1.py.
    public init(parsing s: String) {
        let p = s.split(separator: ",").map(String.init)
        if let h = p.first { hw = h }
        let rest = Array(p.dropFirst())
        if rest.count == 2, Int(rest[0]) != nil, Int(rest[1]) != nil { end = .ring(Int(rest[0])!); route = .ring(Int(rest[1])!); return }
        for r in rest {
            if r.hasPrefix("buf"), let v = Double(r.dropFirst(3)) { route = .km(v) }
            else if r.hasPrefix("end"), let v = Double(r.dropFirst(3)) { end = .km(v) }
            else if r.hasPrefix("ring"), let v = Int(r.dropFirst(4)) { route = .ring(v) }
            else if r.hasPrefix("bord"), let v = Double(r.dropFirst(4)) { route = .border(v) }
            else if r.hasPrefix("hwcor"), let v = Double(r.dropFirst(5)) { hwCorridorKm = v }
            else if r.hasPrefix("long"), let v = Double(r.dropFirst(4)) { var l = long ?? .init(); l.fromKm = v; long = l }
            else if r == "pop" { route = .pop(.infinity) }
            else if r.hasPrefix("pop"), let v = Double(r.dropFirst(3)) { route = .pop(v) }
        }
    }
    public var description: String {
        func d(_ r: Reach) -> String { switch r { case .ring(let n): return "ring\(n)"; case .km(let k): return "\(k)km"; case .border(let k): return "border \(k)km"; case .pop(let k): return k.isFinite ? "search pops within \(k)km" : "search pops" } }
        return "\(hw),end \(d(end)),route \(d(route))" + (hwCorridorKm.map { ",hw within \($0)km" } ?? "")
            + (long.map { ",thinned from \($0.fromKm)km" } ?? "")
    }
}

public struct CellRouteStats {
    public var iterations = 0, localCells = 0, hwCells = 0, hwLevel = "", nodes = 0, edges = 0
    public var fetchedBytes = 0, fetchedFiles = 0, decodedBytes = 0
    public var fetchSeconds = 0.0, decodeSeconds = 0.0, joinSeconds = 0.0, routeSeconds = 0.0, totalSeconds = 0.0
    public var unknownRestrictions = 0, unresolvedRestrictions = 0, droppedBorder = 0
    /// The cells the last route used, by `cells.json` key (`local/10/282/404`).
    public var loaded: Set<String> = []
    public init() {}
}

/// "Is this point within `km` of the route?", with the route's points in a grid of km-sized buckets.
struct Near {
    let pts: [(lat: Double, lon: Double)], km: Double, dy: Double, dx: Double
    var grid: [Int64: [Int]] = [:]
    init(_ pts: [(lat: Double, lon: Double)], km: Double) {
        self.pts = pts; self.km = km
        // buckets as wide as `km` is in degrees at the route's highest latitude, so that a neighbour bucket always reaches far enough
        dy = km / 110.574; dx = km / (111.32 * cos((pts.map { abs($0.lat) }.max() ?? 35) * .pi / 180))
        for (i, p) in pts.enumerated() { grid[Self.key(Int64(floor(p.lat / dy)), Int64(floor(p.lon / dx))), default: []].append(i) }
    }
    static func key(_ a: Int64, _ b: Int64) -> Int64 { a << 32 | Int64(Int32(truncatingIfNeeded: b)) & 0xFFFF_FFFF }
    func contains(_ lat: Double, _ lon: Double) -> Bool {
        let gy = Int64(floor(lat / dy)), gx = Int64(floor(lon / dx))
        let cosLat = cos(lat * .pi / 180)
        for a in (gy - 1)...(gy + 1) { for b in (gx - 1)...(gx + 1) {
            for i in grid[Self.key(a, b)] ?? [] where hypot((pts[i].lat - lat) * 110.574, (pts[i].lon - lon) * 111.32 * cosLat) <= km { return true }
        } }
        return false
    }
}

public final class CellRouter {
    public let store: CellStore
    public var config: CorridorConfig
    /// Constants of the turn and intersection model the joined graphs are routed with (TurnCosts.swift).
    public var intersectionParams = IntersectionParams()
    /// When set, a trip between parts of the set with no road between them ends with `no_road_connection` before any cell is fetched.
    public var connectivity: CellConnectivity?
    /// When set, a trip longer than this many km (straight lines from the origin through the stops to the destination) ends with
    /// `trip_too_long` before any cell is fetched, unless the long-trip loop takes it (`CorridorConfig.long` and `skeleton`): the memory the
    /// ordinary loop needs grows with the length, and a phone has a limit.
    public var maxTripKm: Double?

    func checkLength(_ req: RouteRequest) throws {
        guard let max = maxTripKm else { return }
        let points = [req.origin] + (req.waypoints ?? []) + [req.destination]
        let km = crowKm(points)
        if km > max { throw RouteError(code: "trip_too_long", message: "the trip is \(Int(km)) km as the crow flies; the limit is \(Int(max)) km") }
    }
    public internal(set) var lastGraph: Graph?
    public internal(set) var lastEngine: Engine?
    /// NAV-2: the wider join `routeWithAlternatives` made, until the caller commits it (CellRouterLoaded.swift).
    var wideEngine: Engine?, wideGraph: Graph?
    var wideThinned = false  // that join is `longAlternatives`' and holds main roads only away from the best route
    /// The highway network of the whole set, for long trips (`CorridorConfig.long`).
    /// Bytes the process may still allocate, nil when not known: a long trip then loads fewer roads where there is little (`roadBudget`).
    public var availableMemory: (() -> Int?)?
    public var skeleton: CellSkeleton?
    /// Told how much of a long trip's cells is read, on the thread `route` runs on.
    public var progress: ((CellPlanProgress) -> Void)?
    var planned = CellPlanProgress(bytesRead: 0, bytesWanted: 0)
    /// Told what each step of a long trip did, for measuring.
    public var trace: ((String) -> Void)?

    public init(store: CellStore, config: CorridorConfig = .init()) { self.store = store; self.config = config }

    func exists(_ level: String, _ t: CellTile) -> Bool { store.index.exists(level, t.x, t.y) }

    func tilesNear(_ pts: [(lat: Double, lon: Double)], zoom: Int, level: String, _ reach: CorridorConfig.Reach) -> Set<CellTile> {
        var out = Set<CellTile>()
        switch reach {
        case .ring(let r):
            for p in pts {
                let t = cellTile(lat: p.lat, lon: p.lon, zoom: zoom)
                for dx in -r...r { for dy in -r...r { out.insert(CellTile(t.x + dx, t.y + dy)) } }
            }
        case .border, .pop: break  // see `borderNeighbours` and `popped`
        case .km(let km):
            // the tiles under the square of half-side `km` around each point: sample its corners and edges every <= 8 km, so a radius of
            // more than half a tile still reaches the tiles in between
            let steps = max(1, Int((km / 4).rounded(.up)))
            for p in pts {
                let dlat = km / 110.574, dlon = km / (111.320 * cos(p.lat * .pi / 180))
                for iy in 0...(2 * steps) { for ix in 0...(2 * steps) {
                    let sy = Double(iy - steps) / Double(steps), sx = Double(ix - steps) / Double(steps)
                    out.insert(cellTile(lat: p.lat + sy * dlat, lon: p.lon + sx * dlon, zoom: zoom))
                } }
            }
        }
        return out.filter { exists(level, $0) }
    }

    /// Points at most `step` km apart along a polyline of [lon, lat] pairs.
    static func densify(_ c: [[Double]], step: Double = 1.0) -> [(lat: Double, lon: Double)] {
        guard var prev = c.first else { return [] }
        var out = [(lat: prev[1], lon: prev[0])]
        for q in c.dropFirst() {
            let d = hypot((q[1] - prev[1]) * 110.574, (q[0] - prev[0]) * 111.32 * cos(prev[1] * .pi / 180))
            let k = max(1, Int(d / step))
            for i in 1...k { let f = Double(i) / Double(k); out.append((prev[1] + (q[1] - prev[1]) * f, prev[0] + (q[0] - prev[0]) * f)) }
            prev = q
        }
        return out
    }

    /// Where each loaded cell's border edges start and which cell they lead to, kept so the loop does not decode them again.
    /// The local cells joined into `lastGraph`, when the last request ended with a route inside them.
    var routedLocal: Set<CellTile> = []
    /// After a long trip: the ground on which every road was joined. nil after an ordinary one, whose cells are joined whole.
    var routedFull: TileSet?
    /// And the time (ms, avoided roads at the search's price) of each leg, for its alternatives.
    var routedMs: [UInt64] = [], routedFloor: SearchFloor?

    var borderCache: [String: [(lat: Double, lon: Double, tile: CellTile)]] = [:]

    /// The cells named by border edges that start within `km` of the route points.
    func borderNeighbours(_ route: [(lat: Double, lon: Double)], km: Double, cells: [CellFile], zoom: Int) throws -> Set<CellTile> {
        let near = Near(route, km: km)
        var out = Set<CellTile>()
        for c in cells {
            let ck = "\(c.level)/\(c.x)/\(c.y)"
            if borderCache[ck] == nil {
                let be = try c.array("b_edge", as: UInt32.self), bc = try c.array("b_cell", as: UInt32.self)
                let first = try c.array("first_out", as: UInt32.self), ll = try c.array("n_latlon", as: Int32.self)
                var rows: [(Double, Double, CellTile)] = []
                var node = 0
                for (k, e) in be.enumerated() {
                    while Int(first[node + 1]) <= Int(e) { node += 1 }
                    rows.append((Double(ll[2 * node]) * 1e-7, Double(ll[2 * node + 1]) * 1e-7, CellTile(Int(bc[k] >> 16), Int(bc[k] & 0xFFFF))))
                }
                borderCache[ck] = rows
            }
            for r in borderCache[ck]! where !out.contains(r.tile) && near.contains(r.lat, r.lon) { out.insert(r.tile) }
        }
        return out
    }

    func hwTiles(_ level: String, _ o: Coordinate, _ d: Coordinate) -> Set<CellTile> {
        guard let z = store.index.levels[level]?.zoom else { return [] }
        let a = cellTile(lat: max(o.lat, d.lat) + config.margin, lon: min(o.lon, d.lon) - config.margin, zoom: z)
        let b = cellTile(lat: min(o.lat, d.lat) - config.margin, lon: max(o.lon, d.lon) + config.margin, zoom: z)
        var out = Set<CellTile>()
        for x in a.x...max(a.x, b.x) { for y in a.y...max(a.y, b.y) where exists(level, CellTile(x, y)) { out.insert(CellTile(x, y)) } }
        return out
    }

    /// Routes `req` on the graph of the last route, without fetching or joining anything: what a driver who left the route needs, also with
    /// no connection. nil when there is no such graph, when it has no route for `req`, or when the cells around the points of `req` (the end
    /// radius `route` would load) or under the answer are not all loaded in full (roads and turn bans there are unknown): call `route` then.
    public func reroute(_ req: RouteRequest, cancel: CancelToken? = nil) throws -> (response: RouteResponse, stats: CellRouteStats)? {
        if skeleton == nil || config.long == nil { try checkLength(req) }
        guard let engine = lastEngine, !routedLocal.isEmpty, let zl = store.index.levels["local"]?.zoom else { return nil }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let points = ([req.origin] + (req.waypoints ?? []) + [req.destination]).map { (lat: $0.lat, lon: $0.lon) }
        if let full = routedFull { guard points.allSatisfy({ full.contains(lat: $0.lat, lon: $0.lon) }) else { return nil } }
        else { guard tilesNear(points, zoom: zl, level: "local", config.end).isSubset(of: routedLocal) else { return nil } }
        let resp = engine.route(req, cancel: cancel)
        if resp.error?.code == "cancelled" { throw RouteError(code: "cancelled", message: "the request was cancelled") }
        guard let route = resp.route else { return nil }
        for p in Self.densify(route.geometry.coordinates, step: 0.25) {
            if !routedLocal.contains(cellTile(lat: p.lat, lon: p.lon, zoom: zl)) || routedFull?.contains(lat: p.lat, lon: p.lon) == false { return nil }
        }
        var stats = CellRouteStats()
        stats.localCells = routedLocal.count
        stats.totalSeconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
        return (resp, stats)
    }

    /// Routes `req`. The response is the engine's answer on the joined graph; `lastGraph` is that graph (for mapping `edge_ids` to keys).
    /// `cancel` stops the loop between fetches and stops the engine's search; a cancelled request throws `RouteError` `cancelled`.
    public func route(_ req: RouteRequest, cancel: CancelToken? = nil) throws -> (response: RouteResponse, stats: CellRouteStats) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        // Refusals that need no cells come first: a request that is turned away leaves the loaded roads as they were.
        if let c = connectivity {
            let points = [req.origin] + (req.waypoints ?? []) + [req.destination]
            for (a, b) in zip(points, points.dropFirst()) where !c.mayConnect(a, b, store.index) {
                throw RouteError(code: "no_road_connection", message: "no road connects these points")
            }
        }
        if let long = config.long, let r = try routeLong(req, long, cancel: cancel) { return r }
        try checkLength(req)  // what follows holds every road of every cell
        lastGraph = nil; lastEngine = nil; routedLocal = []; routedFull = nil; wideEngine = nil; wideGraph = nil  // the previous trip's graph and engine are not needed any more
        store.resetCounters()
        var stats = CellRouteStats()
        guard let zl = store.index.levels["local"]?.zoom else { throw CellError.corrupt("no local level in cells.json") }
        let km = hypot((req.origin.lat - req.destination.lat) * 110.574, (req.origin.lon - req.destination.lon) * 111.32 * cos(req.origin.lat * .pi / 180))
        let hwLevel = config.hw == "auto" ? (km < config.hwSwitchKm ? "mid" : "hw") : config.hw
        stats.hwLevel = hwLevel
        let stops = [req.origin] + (req.waypoints ?? []) + [req.destination]  // a trip with stops loads the box of every leg
        let box = zip(stops, stops.dropFirst()).reduce(into: Set<CellTile>()) { $0.formUnion(hwTiles(hwLevel, $1.0, $1.1)) }
        let corridorKm = hwLevel == "hw" && stops.count == 2 && box.count > config.hwBoxSmall ? config.hwCorridorKm : nil
        var hw = box, boxed = corridorKm == nil
        if let ck = corridorKm, let z = store.index.levels[hwLevel]?.zoom {
            let line = Self.densify([[req.origin.lon, req.origin.lat], [req.destination.lon, req.destination.lat]], step: 10)
            hw = tilesNear(line, zoom: z, level: hwLevel, .km(ck)).intersection(box)
        }
        var converged = false
        var local = tilesNear(stops.map { ($0.lat, $0.lon) }, zoom: zl, level: "local", config.end)
        var last: (RouteResponse, Graph, Engine)?
        var widened = 0
        for it in 0..<config.maxIterations {
            stats.iterations = it + 1
            if cancel?.isCancelled == true { throw RouteError(code: "cancelled", message: "the request was cancelled") }
            last = nil  // release the last round's graph and engine before this round's cells are decoded and joined
            var files = try store.cells(local.sorted().map { ("local", $0) } + hw.sorted().map { (hwLevel, $0) }, cancel: cancel)
            if files.isEmpty { throw RouteError(code: "no_cells", message: "no cells for this trip") }
            #if canImport(Darwin)
            if store.scratchDirectory != nil { malloc_zone_pressure_relief(nil, 0) }  // the decoder's buffers
            #endif
            let (g, js) = try CellJoin.join(files, scratch: store.scratchDirectory)
            files.removeAll { $0.level != "local" }  // only the local cells are read again below (border tables)
            #if canImport(Darwin)
            if store.scratchDirectory != nil { malloc_zone_pressure_relief(nil, 0) }  // hand the join's working memory back before the search
            #endif
            stats.joinSeconds += js.seconds
            stats.nodes = js.nodes; stats.edges = js.edges; stats.unknownRestrictions = js.unknownRestrictions
            stats.unresolvedRestrictions = js.unresolvedRestrictions; stats.droppedBorder = js.droppedBorder
            let r0 = DispatchTime.now().uptimeNanoseconds
            let engine = Engine(graph: g, intersectionParams: intersectionParams)
            engine.partlyLoaded = js.partlyLoaded
            var resp: RouteResponse, reached: [Bool] = []
            var watchHw = boxed ? [] : js.hwFrontier
            if !boxed, case .pop = config.route, let z = store.index.levels[hwLevel]?.zoom, zl >= z {
                // a road out of a loaded local cell can lead into a highway cell that is not loaded either
                for f in js.frontier { let t = CellTile(f.tile.x >> (zl - z), f.tile.y >> (zl - z)); if !hw.contains(t) { watchHw.append((f.node, t)) } }
            }
            if case .pop = config.route { (resp, reached) = engine.route(req, cancel: cancel, watching: js.frontier.map(\.node) + watchHw.map(\.node)) }
            else if !watchHw.isEmpty {
                let r = engine.route(req, cancel: cancel, watching: watchHw.map(\.node))
                resp = r.0; reached = [Bool](repeating: false, count: js.frontier.count) + r.1
            }
            else { resp = engine.route(req, cancel: cancel) }
            stats.routeSeconds += Double(DispatchTime.now().uptimeNanoseconds - r0) / 1e9
            last = (resp, g, engine)
            guard resp.status == "ok", let route = resp.route else {
                if !boxed && resp.error?.code != "cancelled" { boxed = true; hw.formUnion(box); continue }  // first: the highway cells of the whole box
                // no route inside what is loaded: widen by one ring, a few times, then give up with the engine's answer
                var grown = local
                for t in local { for dx in -1...1 { for dy in -1...1 where exists("local", CellTile(t.x + dx, t.y + dy)) { grown.insert(CellTile(t.x + dx, t.y + dy)) } } }
                widened += 1
                if grown == local || widened > 3 { converged = true; break }  // the engine's answer stands
                local = grown
                continue
            }
            let pts = Self.densify(route.geometry.coordinates)
            var needHw = Set<CellTile>()
            if corridorKm != nil, !boxed, let z = store.index.levels[hwLevel]?.zoom {
                let straight = hypot((req.origin.lat - req.destination.lat) * 110.574, (req.origin.lon - req.destination.lon) * 111.32 * cos((req.origin.lat + req.destination.lat) / 2 * .pi / 180))
                let ferry = (route.edge_ids ?? []).contains { g.flags($0) & EdgeFlag.ferry != 0 }
                if ferry || route.distance_m / 1000 > config.hwBoxDetour * straight {
                    boxed = true; needHw = box
                } else {
                    let ck = corridorKm!
                    needHw = tilesNear(Self.densify(route.geometry.coordinates, step: 10), zoom: z, level: hwLevel, .km(ck))
                    let near = Near(pts, km: ck), off = reached.count - watchHw.count
                    for (i, f) in watchHw.enumerated() where reached[off + i] && !needHw.contains(f.tile) {
                        let c = g.coord(node: Int(f.node))
                        if near.contains(c.lat, c.lon) { needHw.insert(f.tile) }
                    }
                    needHw.formIntersection(box)
                }
            }
            var need = tilesNear(pts, zoom: zl, level: "local", config.route)
            if case .border(let km) = config.route {
                need = try borderNeighbours(pts, km: km, cells: files.filter { $0.level == "local" }, zoom: zl)
                for p in pts { need.insert(cellTile(lat: p.lat, lon: p.lon, zoom: zl)) }  // the cells the route itself crosses
                need = need.filter { exists("local", $0) }
            }
            if case .pop(let km) = config.route {
                need = Set(pts.map { cellTile(lat: $0.lat, lon: $0.lon, zoom: zl) })  // the cells the route itself crosses
                let near = km.isFinite ? Near(pts, km: km) : nil
                for (i, f) in js.frontier.enumerated() where reached[i] && !need.contains(f.tile) {
                    if let n = near { let c = g.coord(node: Int(f.node)); if !n.contains(c.lat, c.lon) { continue } }
                    need.insert(f.tile)
                }
                need = need.filter { exists("local", $0) }
            }
            if need.isSubset(of: local) && needHw.isSubset(of: hw) { converged = true; break }
            local.formUnion(need); hw.formUnion(needHw)
        }
        guard let (resp, g, engine) = last else { throw CellError.corrupt("no route attempt") }
        // A route that still leaves what is loaded has roads and turn bans that were never read in full: it is not an answer.
        if !converged && resp.status == "ok" { throw RouteError(code: "not_converged", message: "the route kept needing more cells after \(config.maxIterations) rounds") }
        lastGraph = g; lastEngine = engine
        if resp.status == "ok" { routedLocal = local }
        stats.localCells = local.count; stats.hwCells = hw.count
        stats.fetchedBytes = store.fetchedBytes; stats.fetchedFiles = store.fetchedFiles; stats.decodedBytes = store.decodedBytes
        stats.fetchSeconds = store.fetchSeconds; stats.decodeSeconds = store.decodeSeconds
        stats.loaded = Set(local.compactMap { store.index.row("local", $0.x, $0.y)?.key } + hw.compactMap { store.index.row(hwLevel, $0.x, $0.y)?.key })
        stats.totalSeconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
        return (resp, stats)
    }
}
