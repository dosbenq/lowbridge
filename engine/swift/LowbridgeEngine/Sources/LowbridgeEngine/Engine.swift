// Answers route.md requests: validate, snap to the nearest edge, search, build the response.
import Foundation

typealias LL = (lat: Double, lon: Double)

/// Local planar metres around a reference latitude (fine at snapping / bearing scale).
@inline(__always) func xy(_ p: LL, _ cosLat: Double) -> (x: Double, y: Double) { (p.lon * 111_320 * cosLat, p.lat * 110_574) }
func dist(_ a: LL, _ b: LL) -> Double {
    let c = cos((a.lat + b.lat) / 2 * .pi / 180), p = xy(a, c), q = xy(b, c)
    return ((p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y)).squareRoot()
}
func bearing(_ a: LL, _ b: LL) -> Double {
    let c = cos((a.lat + b.lat) / 2 * .pi / 180), p = xy(a, c), q = xy(b, c)
    let d = atan2(q.x - p.x, q.y - p.y) * 180 / .pi
    return (d + 360).truncatingRemainder(dividingBy: 360).rounded()
}

/// Uniform grid of edge ids over the graph, cell = 0.01 degree.
struct SnapIndex {
    static let cell = 0.01
    let minLat: Double, minLon: Double, rows: Int, cols: Int
    let first: [UInt32], items: [UInt32]

    /// `progress` gets the fraction done (0...1) about a hundred times while the two edge passes run.
    init(_ g: Graph, progress: ((Double) -> Void)? = nil) {
        var la0 = 90.0, lo0 = 180.0, la1 = -90.0, lo1 = -180.0
        for u in 0..<g.nodeCount { let p = g.coord(node: u); la0 = min(la0, p.lat); lo0 = min(lo0, p.lon); la1 = max(la1, p.lat); lo1 = max(lo1, p.lon) }
        minLat = la0 - Self.cell; minLon = lo0 - Self.cell
        rows = Int((la1 - minLat) / Self.cell) + 2; cols = Int((lo1 - minLon) / Self.cell) + 2
        // Each edge's distinct cells (of its points and of steps along long segments) are listed once, then counted and filled in.
        let rows = rows, cols = cols, la = minLat, lo = minLon, n = g.edgeCount, step = max(n / 100, 1)
        var f = [UInt32](repeating: 0, count: rows * cols + 1), list: [UInt32] = [], ends = [Int](repeating: 0, count: n)
        list.reserveCapacity(n + n / 4)
        for e in 0..<n {
            let start = list.count
            func add(_ lat: Double, _ lon: Double) {
                let k = UInt32(Self.key((lat, lon), la, lo, rows, cols))
                var i = list.count - 1
                while i >= start { if list[i] == k { return }; i -= 1 }  // the last one first: nearly always the same cell
                list.append(k)
                f[Int(k) + 1] += 1
            }
            var from: LL?
            g.walk(e) { lat, lon in
                if let a = from {
                    let steps = Int(max(abs(lat - a.lat), abs(lon - a.lon)) / (Self.cell / 2)) + 1
                    for s in 1...steps { let t = Double(s) / Double(steps); add(a.lat + t * (lat - a.lat), a.lon + t * (lon - a.lon)) }
                } else {
                    add(lat, lon)
                }
                from = (lat, lon)
            }
            ends[e] = list.count
            if e % step == 0 { progress?(Double(e) / Double(n) * 0.9) }
        }
        for i in 0..<(rows * cols) { f[i + 1] += f[i] }
        var fill = f, it = [UInt32](repeating: 0, count: Int(f.last!)), at = 0
        for e in 0..<n {
            while at < ends[e] { let k = Int(list[at]); it[Int(fill[k])] = UInt32(e); fill[k] += 1; at += 1 }
            if e % step == 0 { progress?(0.9 + Double(e) / Double(n) * 0.1) }
        }
        first = f; items = it
    }
    /// The grid covers the junctions. A road can bulge out past the last of them (a lake crossing, a coast road): its points out there count in the nearest
    /// border cell, and `near` looks them up the same way.
    static func key(_ p: LL, _ la: Double, _ lo: Double, _ rows: Int, _ cols: Int) -> Int {
        min(max(Int((p.lat - la) / cell), 0), rows - 1) * cols + min(max(Int((p.lon - lo) / cell), 0), cols - 1)
    }
    /// Candidate edges in the 3x3 cells around p (covers at least ~900 m in North Carolina).
    func near(_ p: LL) -> [Int] {
        let r = min(max(Int((p.lat - minLat) / Self.cell), 0), rows - 1), c = min(max(Int((p.lon - minLon) / Self.cell), 0), cols - 1)
        var out: [Int] = []
        for rr in (r - 1)...(r + 1) where rr >= 0 && rr < rows {
            for cc in (c - 1)...(c + 1) where cc >= 0 && cc < cols {
                let k = rr * cols + cc
                for i in Int(first[k])..<Int(first[k + 1]) { out.append(Int(items[i])) }
            }
        }
        return out
    }
}

struct Snap { var edge: Int; var frac: Double; var point: LL; var dist: Double }

/// Cut a polyline to the part between length fractions a <= b.
func cut(_ pts: [LL], _ a: Double, _ b: Double) -> [LL] {
    if a <= 0 && b >= 1 { return pts }
    var cum = [0.0]
    for i in 1..<pts.count { cum.append(cum[i - 1] + dist(pts[i - 1], pts[i])) }
    let total = cum.last!
    func at(_ f: Double) -> (LL, Int) {
        let d = f * total
        var i = 1
        while i < pts.count - 1 && cum[i] < d { i += 1 }
        let seg = cum[i] - cum[i - 1], t = seg > 0 ? min(max((d - cum[i - 1]) / seg, 0), 1) : 0
        return ((pts[i - 1].lat + t * (pts[i].lat - pts[i - 1].lat), pts[i - 1].lon + t * (pts[i].lon - pts[i - 1].lon)), i)
    }
    let (pa, ia) = at(a), (pb, ib) = at(b)
    return [pa] + (ia < ib ? Array(pts[ia..<ib]) : []) + [pb]
}

public final class Engine {
    public let graph: Graph
    let router: Router
    lazy var snapIndex: SnapIndex = { snapBuilt = true; return SnapIndex(graph) }()
    private var snapBuilt = false
    let info: GraphInfo
    /// Set for a graph joined from cells: where its roads are not all loaded (VehicleAccess.swift, `rim`).
    var partlyLoaded: PartlyLoaded?
    /// Known towns, for a graph that is missing their side streets (Cells/TownSquares.swift). Set before the first route.
    var towns: TownSquares?
    let bbox: [Double]?
    public internal(set) var model: CostModel?     // nil when no (valid) speeds file: "learned" falls back to speed limits
    /// Constants of the turn and intersection model (TurnCosts.swift); setting them rebuilds the model on next use.
    public var intersectionParams: IntersectionParams { didSet { intersectionModel = nil } }
    var intersectionModel: IntersectionModel?
    /// Values of the calm profile (`options.calm`, CalmRoutes.swift).
    public var calmParams = CalmParams() { didSet { intersectionModel?.calmVariants = [:]; intersectionModel?.calmCostCache = [] } }
    /// Values of "Avoid hard lefts" (`options.no_hard_lefts`, HardLefts.swift).
    public var hardLeftParams = HardLeftParams()
    /// Values of "Arrive on the right side" (`options.arrive_curb_side`, CurbSide.swift).
    public var curbParams = CurbParams()
    /// Values of "Prefer my usual roads" (`options.usual`, UsualWays.swift).
    public var usualParams = UsualParams()
    /// The turn and intersection model for `intersectionParams`: built by `prepare()`, else on first use (about 1 s on the NC graph).
    public var intersections: IntersectionModel {
        if let m = intersectionModel { return m }
        let m = IntersectionModel(graph, intersectionParams, towns: towns); intersectionModel = m; return m
    }
    var avoidCache: [String: EdgeCosts] = [:]
    /// Way ids of roads whose direction or access changes by the hour (TimedRoads.swift). Set before the first route.
    var timedRoads = TimedRoads.bundled
    lazy var timedEdges: [UInt32] = timedRoads.isEmpty ? [] : (0..<graph.edgeCount).filter { timedRoads[graph.wayId($0)] != nil }.map(UInt32.init)
    /// Requests run one at a time: the search scratch (`router`), `avoidCache` and the lazy indexes are shared and not thread safe.
    /// Everything else a request produces (its cost model, its alternatives) is local to it and comes back in the result (#148).
    let requestLock = NSLock()
    /// Edges with a vehicle restriction or conditionals (flag bits 8 / 9), found on first use.
    lazy var limitEdges: [UInt32] = (0..<graph.edgeCount).filter { graph.flags($0) & 768 != 0 }.map(UInt32.init)
    lazy var condEdges: [UInt32] = limitEdges.filter { graph.flags(Int($0)) & 512 != 0 }

    public convenience init(graphPath: String, speedsPath: String? = nil, intersectionParams: IntersectionParams = .init()) throws {
        self.init(graph: try Graph(path: graphPath), speedsPath: speedsPath, intersectionParams: intersectionParams)
    }

    /// An engine over a graph that is already open (WW-7: the graph a `CellJoin` made from fetched cells).
    public init(graph g: Graph, speedsPath: String? = nil, intersectionParams: IntersectionParams = .init()) {
        graph = g
        self.intersectionParams = intersectionParams
        model = speedsPath.flatMap { try? CostModel(path: $0, graph: g) }
        router = Router(graph: graph)
        let m = graph.metadata
        info = GraphInfo(region: m["region"] as? String ?? "", osm_timestamp: m["osm_timestamp"] as? String ?? "",
                         built_at: m["built_at"] as? String ?? "")
        bbox = (m["bbox"] as? [NSNumber])?.map { $0.doubleValue }
    }

    /// Build the snap index and the turn and intersection model now instead of on the first request. `progress` gets the fraction done (0...1) from the calling
    /// thread, so a UI can show "Preparing map" (#182); it is not called for the index when it already exists.
    public func prepare(progress: ((Double) -> Void)? = nil) {
        requestLock.withLock {
            if !snapBuilt { snapBuilt = true; snapIndex = SnapIndex(graph) { progress?($0 * 0.8) } }  // the index is most of the work
            progress?(0.8)
            _ = condEdges
            _ = timedEdges
            _ = intersections  // the default cost model (route.md 1.11): built here, not on the first request (#198)
            progress?(0.9)
            router.reserve()  // and its edge-based label buffers
            progress?(1)
        }
    }

    /// Routes `req` and reports, for each of `nodes`, whether a search of this request popped it (WW-7: the cell router's frontier).
    func route(_ req: RouteRequest, cancel: CancelToken? = nil, watching nodes: [UInt32]) -> (RouteResponse, [Bool]) {
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: max(graph.nodeCount, 1))
        buf.initialize(repeating: 0, count: max(graph.nodeCount, 1))
        requestLock.withLock { router.popped = buf }
        defer { requestLock.withLock { router.popped = nil }; buf.deallocate() }
        let resp = route(req, cancel: cancel)
        return (resp, nodes.map { buf[Int($0)] != 0 })
    }

    /// `arriving`: for a destination or stop. A motorway or trunk road must then be 40 m nearer than a street to be taken: a place
    /// is not reached from one, and a tunnel under a market is often a few metres nearer than the street it stands on.
    func snap(_ c: Coordinate, _ o: SearchOptions, skipping: Set<Int> = [], arriving: Bool = false) -> Snap? {
        let p: LL = (c.lat, c.lon)
        let cosLat = cos(c.lat * .pi / 180), q = xy(p, cosLat)
        var best: Snap?, bestScore = Double.infinity
        for e in snapIndex.near(p) {
            if o.blocked.contains(UInt32(e)) || skipping.contains(e) { continue }
            var along = 0.0, bestHere: (d: Double, at: Double, pt: LL)?, from: LL?
            graph.walk(e) { lat, lon in
                defer { from = (lat, lon) }
                guard let p = from else { return }
                let a = xy(p, cosLat), b = xy((lat, lon), cosLat)
                let dx = b.x - a.x, dy = b.y - a.y, len2 = dx * dx + dy * dy
                let t = len2 > 0 ? min(max(((q.x - a.x) * dx + (q.y - a.y) * dy) / len2, 0), 1) : 0
                let px = a.x + t * dx, py = a.y + t * dy
                let d = ((q.x - px) * (q.x - px) + (q.y - py) * (q.y - py)).squareRoot()
                let segLen = len2.squareRoot()
                if bestHere == nil || d < bestHere!.d {
                    bestHere = (d, along + t * segLen, (p.lat + t * (lat - p.lat), p.lon + t * (lon - p.lon)))
                }
                along += segLen
            }
            if let h = bestHere, h.d <= 500, case let score = h.d + (arriving && graph.roadClass(e) <= 1 ? 40 : 0), score < bestScore {
                bestScore = score
                best = Snap(edge: e, frac: along > 0 ? h.at / along : 0, point: h.pt, dist: h.d)
            }
        }
        return best
    }

    public func route(json: Data) -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let req = try? JSONDecoder().decode(RouteRequest.self, from: json) else {
            return try! enc.encode(RouteResponse(status: "error", error: RouteError(code: "invalid_request", message: "malformed request JSON"),
                                                 meta: Meta(graph: info, compute_ms: 0)))
        }
        return try! enc.encode(route(req))
    }

    /// Safe to call from several threads: requests are served one at a time. `cancel`: another thread may cancel the request,
    /// even one still waiting for its turn; it ends within a few ms with the error code `cancelled` (#155).
    public func route(_ req: RouteRequest, cancel: CancelToken? = nil) -> RouteResponse {
        requestLock.lock(); defer { requestLock.unlock() }
        let t0 = DispatchTime.now().uptimeNanoseconds
        var resp: RouteResponse
        let ctx = RequestContext(cancel: cancel)
        do { let c = try (wantsNoHardLefts(req) ? computeAvoidingLefts(req, ctx) : wantsCalm(req) ? computeCalm(req, ctx) : compute(req, ctx)); resp = RouteResponse(status: "ok", route: c.route, meta: Meta(graph: info, compute_ms: 0)); resp.routes = c.routes }
        catch let e as RouteError { resp = RouteResponse(status: "error", error: e, meta: Meta(graph: info, compute_ms: 0)) }
        catch { resp = RouteResponse(status: "error", error: RouteError(code: "internal", message: "\(error)"), meta: Meta(graph: info, compute_ms: 0)) }
        resp.meta.cost_model = ctx.model
        resp.meta.intersection_costs = ctx.intersections ? true : nil
        if resp.status == "ok", wantsUsualWays(req) { preferUsualWays(&resp, req, ctx) }  // UsualWays.swift
        if ctx.traffic != nil { annotateTraffic(&resp, ctx) }  // LB-199: route.traffic, meta.traffic (Traffic.swift)
        resp.meta.compute_ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        return resp
    }

    /// Departure time (the request's, or `override`, or now), request options and their validation: shared by `compute` and `detours`.
    func checkedOptions(_ req: RouteRequest, at override: Date?) throws -> (departure: Date, opt: RouteOptions?, cm: String) {
        func bad(_ m: String) -> RouteError { RouteError(code: "invalid_request", message: m) }
        var departure = Date()
        if let t = req.departure_time {
            guard let d = ISO8601DateFormatter().date(from: t) else { throw bad("bad departure_time") }
            departure = d
        }
        if let d = override { departure = d }
        let opt = req.options
        let cm = opt?.cost_model ?? "base"
        if !["base", "speed_limit", "learned"].contains(cm) { throw RouteError(code: "unsupported_option", message: "cost_model \(cm)") }
        if let l = opt?.language, l != "en-US" { throw RouteError(code: "unsupported_option", message: "language \(l)") }
        if let n = opt?.alternatives, !(0...3).contains(n) { throw bad("options.alternatives must be 0-3") }
        if let u = opt?.units, u != "imperial" && u != "metric" { throw RouteError(code: "unsupported_option", message: "units \(u)") }
        return (departure, opt, cm)
    }

    /// What the search of a request runs with: cost model, avoid penalties, and the vehicle filter's closed edges.
    struct Setup { var o: SearchOptions; var fallback: Warning?; var avoid: Avoid; var vf: VehicleFilter; var vehBlocks: [UInt32: Block] }
    func searchSetup(_ req: RouteRequest, _ ctx: RequestContext, departure: Date, cm: String, at override: Date?) throws -> Setup {
        let opt = req.options
        var o = SearchOptions()
        o.cancel = ctx.cancel
        var fallback: Warning? = nil
        if cm == "learned" {
            if let m = model {
                o.costs = m.costs(departure: override ?? req.departure_time.flatMap { ISO8601DateFormatter().date(from: $0) })
                ctx.model = "learned"
            } else {
                fallback = Warning(code: "cost_model_fallback", message: "no speeds file loaded; used speed-limit costs")
            }
        }
        if opt?.intersection_costs != false {  // default on (#198); TurnCosts.swift: edge delays in the weights, turn costs in the search
            let t = intersections
            o.turns = t
            o.costs = o.costs.map { t.learnedCosts($0) } ?? t.baseCosts(req.departure_time == nil ? .midday  // no departure time: a midday trip, whatever the clock says
                : t.timeOfDay(override ?? departure, lon: req.origin.lon, km: dist((req.origin.lat, req.origin.lon), (req.destination.lat, req.destination.lon)) / 1000))
            ctx.intersections = true
        }
        o.hgv = req.vehicle?.hgv ?? false
        let avoid = Avoid(tolls: opt?.avoid_tolls ?? false, highways: opt?.avoid_highways ?? false, ferries: opt?.avoid_ferries ?? false)
        // Heavy trucks: the route is chosen by LB-197's times and reported at the new ones (TurnCosts.swift, NAV-3). Learned costs choose for themselves.
        if o.hgv, let t = o.turns, ctx.model != "learned" { o.choice = t.truckChoice(); o.searchCosts = o.choice }
        o.bound = o.choice ?? o.costs
        if avoid.any { o.searchCosts = avoidCosts(avoid, base: o.choice ?? o.costs) }  // Avoid.swift
        if !o.hgv, let t = o.turns, let base = o.searchCosts ?? o.costs, let p = t.preferenceCosts(base) { o.searchCosts = p }  // NAV-3: minor roads, route choice only
        if let t = req.traffic { applyTraffic(t, req, &o, ctx) }  // LB-199: live speeds and closures on top (Traffic.swift)
        if let s = ctx.calmScale, let t = o.turns, !o.hgv, let base = o.searchCosts ?? o.costs {  // ND-6: heavier costs on hard turns, for choosing only (CalmRoutes.swift)
            let v = t.calmVariant(calmParams, strength: s)
            o.searchCosts = v.calmCosts(base, calmParams, strength: s)
            o.turns = v
        }
        if let ms = ctx.leftMs, let t = o.turns, !o.hgv { o.turns = t.avoidingLefts(intersections.leftTurns, ms: ms) }  // for choosing only (HardLefts.swift)
        if let u = ctx.usual, let t = o.turns, !o.hgv { o.turns = t.preferring(u.turns, ms: u.ms) }  // for choosing only (UsualWays.swift)
        var vf = VehicleFilter(graph, req.vehicle, at: departure)
        vf.partlyLoaded = partlyLoaded
        let vehBlocks = vf.blocks(req.vehicle == nil ? condEdges : limitEdges)
        o.blocked = Set(vehBlocks.keys); o.inactiveRestrictions = vf.inactiveRestrictions()
        return Setup(o: o, fallback: fallback, avoid: avoid, vf: vf, vehBlocks: vehBlocks)
    }

    /// `at` replaces the request's departure time (a later waypoint leg, Waypoints.swift); `addTripConstant: false` leaves the learned per-trip constant to the caller.
    /// `computeNearest`, and when the nearest road leads nowhere (a one-way aisle in a parking lot behind a turn ban), the
    /// next roads within 120 m of that end. A driver leaving the lot they were routed into must not be told there is no route.
    /// `moveOrigin`: false for a leg after a stop, which has to start exactly where the leg before it ended.
    func compute(_ req: RouteRequest, _ ctx: RequestContext, at override: Date? = nil, addTripConstant: Bool = true, moveOrigin: Bool = true) throws -> Computed {
        do { return try payingToll(req, computeNearest(req, ctx, at: override, addTripConstant: addTripConstant), ctx, at: override, addTripConstant: addTripConstant) }
        catch let e as RouteError where e.code == "no_route" && (req.waypoints ?? []).isEmpty {
            for atOrigin in moveOrigin ? [true, false] : [false] {
                for c in nextRoads(atOrigin ? req.origin : req.destination) {
                    var r = req
                    if atOrigin { r.origin.lat = c.lat; r.origin.lon = c.lon } else { r.destination.lat = c.lat; r.destination.lon = c.lon }
                    do { return try computeNearest(r, ctx, at: override, addTripConstant: addTripConstant) }
                    catch let again as RouteError where again.code == "no_route" { continue }
                }
            }
            throw e
        }
    }

    /// Avoid tolls prices each toll road on its own, so where a toll cannot be avoided the search can leave a toll bridge and come
    /// back on to skip part of it. The driver pays just the same. So unless avoiding saves at least half the tolled distance,
    /// take the ordinary route and say the toll could not be avoided. Legs of a trip with stops are each handled by `compute`.
    private func payingToll(_ req: RouteRequest, _ avoided: Computed, _ ctx: RequestContext, at override: Date?, addTripConstant: Bool) throws -> Computed {
        guard req.options?.avoid_tolls == true, (req.waypoints ?? []).isEmpty, let kept = avoided.route.tolls, kept.has_toll else { return avoided }
        var plain = req
        plain.options?.avoid_tolls = false
        ctx.tollUnavoidable = true  // its warnings say the toll could not be avoided
        defer { ctx.tollUnavoidable = false }
        let ordinary = try computeNearest(plain, ctx, at: override, addTripConstant: addTripConstant)
        guard let paid = ordinary.route.tolls, kept.length_m >= 0.5 * paid.length_m else { return avoided }
        return ordinary
    }

    /// Points on the next few roads near `c` after the nearest one (which already failed).
    private func nextRoads(_ c: Coordinate) -> [Coordinate] {
        var skip = Set<Int>(), out: [Coordinate] = []
        for i in 0..<4 {
            guard let s = snap(c, SearchOptions(), skipping: skip), s.dist <= 120 else { break }
            if i > 0 { out.append(Coordinate(lat: s.point.lat, lon: s.point.lon)) }
            skip.insert(s.edge)
            if let t = graph.twin(s.edge) { skip.insert(t) }
        }
        return out
    }

    /// The most a route goes round to keep off roads that change by the hour.
    static let timedDetourMs: Int64 = 20 * 60 * 1000

    /// `useTimed`: the search may use roads that change direction or close by the hour (set when there is no other way).
    /// `openTimed`: the edges of such roads that it may use. A retry is a whole new calculation with more of them open, so
    /// that every other rule (destination-only roads, the vehicle's limits) is worked out again. `judge`: see `timedDetourMs`.
    private func computeNearest(_ req: RouteRequest, _ ctx: RequestContext, at override: Date?, addTripConstant: Bool, useTimed: Bool = false,
                                openTimed: Set<UInt32> = [], judge: Bool = true) throws -> Computed {
        if let w = req.waypoints, !w.isEmpty { return Computed(route: try computeVia(req, w, ctx)) }  // Waypoints.swift
        if ctx.cancelled { throw RouteError.cancelled }
        func bad(_ m: String) -> RouteError { RouteError(code: "invalid_request", message: m) }
        let heading = req.start_heading_deg ?? req.origin.heading_deg
        if let h = heading, !(0...360).contains(h) { throw bad("start_heading_deg out of range") }
        for c in [req.origin, req.destination] where !(-90...90).contains(c.lat) || !(-180...180).contains(c.lon) {
            throw bad("coordinate out of range")
        }
        if let v = req.vehicle, [v.height_m, v.width_m, v.length_m, v.weight_kg, v.axle_load_kg, v.axles.map(Double.init)].contains(where: { ($0 ?? 0) < 0 }) {
            throw bad("negative vehicle dimension")
        }
        let (departure, opt, cm) = try checkedOptions(req, at: override)
        if let b = bbox, b.count == 4 {
            for c in [req.origin, req.destination] where c.lon < b[0] || c.lat < b[1] || c.lon > b[2] || c.lat > b[3] {
                throw RouteError(code: "out_of_region", message: "point outside the graph bbox")
            }
        }
        let setup = try searchSetup(req, ctx, departure: departure, cm: cm, at: override)
        var o = setup.o
        let (fallback, avoid, vf) = (setup.fallback, setup.avoid, setup.vf)
        var vehBlocks = setup.vehBlocks
        let chosenBy = o.choice ?? o.costs  // the times the search compares
        let reportTurns = ctx.calmScale != nil || ctx.leftMs != nil || ctx.usual != nil ? intersections : o.turns  // times and hard turns are the ordinary model's, also for a calm search (ND-6)
        func ex(_ e: Int) -> Int64 { o.searchCosts.map { Int64($0.wt[e]) - Int64(chosenBy?.wt[e] ?? graph.weightMs(e)) } ?? 0 }  // penalty on edge e
        // `o` closes what this vehicle may not use at the departure time; `free` ignores that, for the detour comparison.
        guard let so = snap(req.origin, o), let sd = snap(req.destination, o, arriving: true) else {
            throw RouteError(code: "no_road_nearby", message: "no routable edge within 500 m")
        }
        // Destination-only roads stay open only at the two ends (VehicleAccess.swift); `free` keeps them closed too.
        let sides = { (s: Snap) -> [Int] in [s.edge] + (self.graph.twin(s.edge).map { [$0] } ?? []) }
        // Roads that change by the hour are closed after the ends are snapped, so a car already on one is not moved off it.
        var closedByTime = false
        if !useTimed {
            for (e, b) in timedBlocks(ends: Set((sides(so) + sides(sd)).map { graph.wayId($0) })) where vehBlocks[e] == nil && !openTimed.contains(e) {
                vehBlocks[e] = b; o.blocked.insert(e); closedByTime = true
            }
        }
        let destClosed = vf.closedDestinationOnly(limitEdges, origin: sides(so), destination: sides(sd))
        var free = o
        let hard = o.blocked  // closed whatever the destination-only rule says
        free.blocked = destClosed
        o.blocked.formUnion(destClosed)
        // Seeds: the snapped edge and its twin. Forward cost = rest of the edge after the point,
        // backward cost = the part of the edge before the point.
        var fs: [(Int, Int64)] = [], bs: [(Int, Int64)] = [], startFrac: [Int: Double] = [:], endFrac: [Int: Double] = [:]
        /// Time of the part [a, b] of edge e.
        func ms(_ e: Int, _ a: Double, _ b: Double) -> Int64 { chosenBy?.partMs(e, a, b) ?? Int64((Double(graph.weightMs(e)) * (b - a)).rounded()) }
        let oe = [(so.edge, so.frac)] + (graph.twin(so.edge).map { [($0, 1 - so.frac)] } ?? [])
        let de = [(sd.edge, sd.frac)] + (graph.twin(sd.edge).map { [($0, 1 - sd.frac)] } ?? [])
        let pen = heading.map { startPenalties(oe.map { $0.0 }, at: so.point, heading: $0) } ?? [:]  // StartHeading.swift
        for (e, f) in oe { fs.append((e, ms(e, f, 1) + ex(e) + (pen[e] ?? 0))); startFrac[e] = f }
        for (e, f) in de { bs.append((e, ms(e, 0, f) + ex(e))); endFrac[e] = f }
        // A point on a junction (within 1 m of an edge end) may leave or arrive over any of its edges.
        func ends(_ sn: Snap) -> [Int] {
            let l = graph.lengthM(sn.edge)
            return (l * sn.frac < 1 ? [graph.source(sn.edge)] : []) + (l * (1 - sn.frac) < 1 ? [graph.target(sn.edge)] : [])
        }
        func run(_ o: SearchOptions) -> SearchResult? {
            var r = router.search(fromEdges: fs, toEdges: bs, fromNodes: ends(so), toNodes: ends(sd), o)
            // Both points on one edge, destination ahead of the origin: drive along it.
            for (e, f) in oe { if let g = endFrac[e], g >= f, ms(e, f, g) + ex(e) + (pen[e] ?? 0) < r?.costMs ?? .max, !o.blocked.contains(UInt32(e)) {
                r = SearchResult(costMs: ms(e, f, g) + ex(e) + (pen[e] ?? 0), edges: [e], settled: r?.settled ?? 0) } }
            return r
        }
        // Search without the filter first. If its route avoids every closed edge it is also the vehicle's best route
        // (one search); else the closed edges it uses explain the detour, and the real search follows.
        var r: SearchResult?, hit: [(Int, Block)] = [], directMs: Int64? = nil  // directMs: the travel time with nothing closed
        /// Time over a result's roads without the penalties that only steer the choice; rough (whole edges, no turns).
        func travel(_ s: SearchResult) -> Int64 { s.edges.reduce(0) { $0 + Int64(chosenBy?.wt[$1] ?? graph.weightMs($1)) } }
        func search() {
            r = vehBlocks.isEmpty ? run(o) : run(free); hit = []; directMs = r.map(travel)
            guard !vehBlocks.isEmpty, let c = r else { return }
            var seen = Set<UInt64>()
            for e in c.edges { if let b = vehBlocks[UInt32(e)], seen.insert(graph.wayId(e)).inserted { hit.append((e, b)) } }
            if !hit.isEmpty { r = run(o) }
        }
        search()
        if r == nil && ctx.cancelled { throw RouteError.cancelled }  // the search stopped early: not "no route"
        // Nodes the route can leave the origin's edge by / come onto the destination's edge by.
        let outNodes = oe.filter { !hard.contains(UInt32($0.0)) }.map { graph.target($0.0) } + ends(so)
        let inNodes = de.filter { !hard.contains(UInt32($0.0)) }.map { graph.source($0.0) } + ends(sd)
        // No route: an end may be closed in by destination-only roads, which are open to exactly that trip (#341, VehicleAccess.swift).
        var openOut = Set<UInt32>(), openIn = Set<UInt32>()
        if r == nil, !destClosed.isEmpty {
            // Once with the vehicle's closed roads as walls, and once without: what a car could leave over tells the error below which limit
            // stops this vehicle. `hard` stays closed for the vehicle's own search either way.
            for h in vehBlocks.isEmpty ? [hard] : [hard, []] {
                openOut.formUnion(vf.openedAtEnds(destClosed, hard: h, nodes: outNodes, forward: true))
                openIn.formUnion(vf.openedAtEnds(destClosed, hard: h, nodes: inNodes, forward: false))
            }
            if !(openOut.isEmpty && openIn.isEmpty) {
                free.blocked = destClosed.subtracting(openOut).subtracting(openIn)
                o.blocked = hard.union(free.blocked)
                search()
                if r == nil && ctx.cancelled { throw RouteError.cancelled }
            }
        }
        // An end that can only be left (or reached) along a road that changes by the hour: open just as much of it as that takes,
        // so a timed road further along the trip stays closed. `openedAtEnds` is the rule for destination-only roads (#341).
        if r == nil && closedByTime {
            let timed = Set(vehBlocks.filter { $0.value.timed != nil }.map { $0.key })
            var open = vf.openedAtEnds(timed, hard: hard.subtracting(timed), nodes: outNodes, forward: true)
            open.formUnion(vf.openedAtEnds(timed, hard: hard.subtracting(timed), nodes: inNodes, forward: false))
            if !open.isEmpty {
                return try computeNearest(req, ctx, at: override, addTripConstant: addTripConstant, openTimed: openTimed.union(open), judge: judge)
            }
        }
        // Only roads that change by the hour may stand in the way: use them, and say what to check (`timedWarnings`).
        if r == nil && closedByTime { return try computeNearest(req, ctx, at: override, addTripConstant: addTripConstant, useTimed: true) }
        guard let r else {
            if hit.isEmpty {
                var u = o; u.blocked.subtract(destClosed)
                if !destClosed.isEmpty && run(u) != nil { throw RouteError(code: "no_legal_route", message: "every route passes through a destination-only road") }
                throw RouteError(code: "no_route", message: "origin and destination are not connected")
            }
            throw noLegalRoute(hit, vehBlocks, vf, closed: o.blocked, outNodes: outNodes, inNodes: inNodes)
        }
        var seenTimed = Set<String>()  // a road that changes by the hour is many ways: one warning a name
        let warn = hit.filter { $0.1.timed == nil || seenTimed.insert(roadName($0.0) ?? "").inserted }.map { (e, b) -> Warning in
            let name = roadName(e) ?? "an unnamed road"
            let p = graph.coord(node: graph.source(e))
            return Warning(code: b.timed != nil ? "timed_road_avoided" : b.missing != nil ? "unverified_limits" : b.assumed ? "conditional_assumed" : "restriction_detour",
                           message: "Avoids \(name): " + b.text, location: Coordinate(lat: p.lat, lon: p.lon), maneuver_index: nil, osm_way_id: graph.wayId(e))
        }
        let dest = [(so, "origin", req.origin), (sd, "destination", req.destination)].filter { vf.destinationOnly($0.0.edge) }.map {
            Warning(code: "destination_only", message: "Your \($0.1) is on a destination-only road", location: $0.2, maneuver_index: nil, osm_way_id: graph.wayId($0.0.edge)) }
        /// The destination-only roads a closed-in end was let out (or in) over, one warning an end.
        func openedWarnings(_ edges: [Int]) -> [Warning] {
            [(edges.first { openOut.contains(UInt32($0)) }, "Your origin can only be left over"),
             (edges.last { openIn.contains(UInt32($0)) }, "Your destination can only be reached over")].compactMap { e, text in
                e.map { Warning(code: "destination_only", message: "\(text) a destination-only road" + (roadName($0).map { ", \($0)" } ?? ""), location: start(of: $0), maneuver_index: nil, osm_way_id: graph.wayId($0)) }
            }
        }
        /// The route's last stretch changed to arrive on the destination's side of a wide road, when asked and worth it (CurbSide.swift).
        let curb = wantsCurbSide(req) ? curbTarget(sd, req.destination) : nil
        func curbed(_ r: SearchResult) -> (SearchResult, Double?) {
            guard let curb, let c = o.costs else { return (r, nil) }
            func time(_ edges: [Int]) -> Int64 {  // the ordinary model's time, as `finish` reports it
                let turns = reportTurns?.pathTurns(edges) ?? [], last = edges.count - 1
                return edges.enumerated().reduce(0) { sum, x in
                    let a = x.offset == 0 ? startFrac[x.element] ?? 0 : 0, b = x.offset == last ? endFrac[x.element] ?? 1 : 1
                    return sum + c.partMs(x.element, a, max(a, b)) + (x.offset < turns.count ? turns[x.offset] : 0)
                }
            }
            let changed = arrivingAtCurb(r, curb, o, time: time, startCost: { e in fs.first { $0.0 == e }?.1 ?? 0 }, endCost: { e in bs.first { $0.0 == e }?.1 ?? 0 })
            return changed.map { ($0.result, $0.extra_s) } ?? (r, nil)
        }
        func finish(_ r: SearchResult, curbExtra: Double? = nil) -> Route {
            var found = r
            if o.searchCosts != nil { found.costMs -= r.edges.reduce(0) { $0 + ex($1) } }  // avoid penalties are not travel time
            if let e = r.edges.first, let p = pen[e] { found.costMs -= p }  // a U-turn start was chosen: report the real time
            if o.choice != nil || ctx.calmScale != nil || ctx.leftMs != nil || curbExtra != nil || ctx.usual != nil, let c = o.costs {  // chosen by other times: read the time of this path from the reported ones
                let turns = reportTurns?.pathTurns(r.edges) ?? [], last = r.edges.count - 1
                found.costMs = r.edges.enumerated().reduce(0) { sum, x in
                    let a = x.offset == 0 ? startFrac[x.element] ?? 0 : 0, b = x.offset == last ? endFrac[x.element] ?? 1 : 1
                    return sum + c.partMs(x.element, a, max(a, b)) + (x.offset < turns.count ? turns[x.offset] : 0)
                }
            }
            var route = build(found, startFrac, endFrac, so, sd, units: opt?.units ?? "imperial", costs: ctx.traffic?.typical ?? o.costs,  // LB-199: maneuvers at typical speeds
                               turns: reportTurns, vf: vf)
            if addTripConstant, let c = o.costs { route.duration_s = ((route.duration_s + c.tripConstantS) * 1000).rounded() / 1000 }  // per-trip constant, see speeds.md
            if opt?.lane_corridors == true { route.lane_corridors = laneCorridors(graph, route) }  // LaneCorridor.swift (LB-066)
            var extra: [Warning] = warn + dest
            extra += openedWarnings(r.edges)
            extra += vf.windowWarnings(r.edges, departure: departure, durationS: route.duration_s)
            if let fb = fallback { extra.append(fb) }
            var shown = avoid
            if ctx.tollUnavoidable { shown.tolls = true }
            extra += avoidWarnings(shown, r.edges)
            extra += tollWarnings(shown, r.edges)
            extra += timedWarnings(r.edges)
            // A road the route still uses in part is not also "avoided": one message a driver can act on.
            let kept = Set(r.edges.filter { timedRoads[graph.wayId($0)] != nil }.map { roadName($0) ?? "an unnamed road" })
            extra.removeAll { w in w.code == "timed_road_avoided" && kept.contains { w.message.hasPrefix("Avoids \($0):") } }
            route.warnings += extra
            route.curb = curbExtra.map { CurbArrival(extra_s: $0) }
            return route
        }
        /// A result as it is driven and reported: arriving on the destination's side when asked and worth it.
        func report(_ r: SearchResult) -> Route { let (x, extra) = curbed(r); return finish(x, curbExtra: extra) }
        let route = report(r)
        // Going round is only right while it is a reasonable way round: reversible lanes at a ferry terminal must not send a car
        // 160 km round the water. So the timed roads of the direct route are opened, and that route is kept when its time is
        // better by more than the limit (its warning says what to check). The direct route also ignores the vehicle's limits,
        // so its time only says when to look: a truck sent far round by a low bridge gains little by opening anything.
        if judge && closedByTime, let direct = directMs, travel(r) - direct > Self.timedDetourMs / 2 {
            let ways = Set(hit.filter { $0.1.timed != nil }.map { graph.wayId($0.0) })
            if !ways.isEmpty {
                let more = openTimed.union(timedEdges.filter { ways.contains(graph.wayId(Int($0))) })
                let other = try computeNearest(req, ctx, at: override, addTripConstant: addTripConstant, openTimed: more, judge: false)
                if route.duration_s - other.route.duration_s > Double(Self.timedDetourMs) / 1000 { return other }
            }
        }
        guard let n = opt?.alternatives, n > 0 else { return Computed(route: route) }
        return Computed(route: route, routes: [route] + (try alternatives(n, best: r, bestDuration: route.duration_s, o, fs: fs, bs: bs, run: run, finish: report)))  // Alternatives.swift
    }

    /// Name, else ref, of an edge's road; nil when it has neither. Messages never show a way id (NAV-12b): see `roadPhrase`.
    func roadName(_ e: Int) -> String? { let l = graph.label(e); return !l.name.isEmpty ? l.name : (!l.ref.isEmpty ? l.ref : nil) }
    func start(of e: Int) -> Coordinate { let p = graph.coord(node: graph.source(e)); return Coordinate(lat: p.lat, lon: p.lon) }

    /// `no_legal_route` for a vehicle, saying which limit stops it (#340): when an end is closed in by roads the vehicle may not use, that end and
    /// the limit on them; else the first limit on the car route. `hit`: the closed roads of the car route, in order.
    func noLegalRoute(_ hit: [(Int, Block)], _ vehBlocks: [UInt32: Block], _ vf: VehicleFilter, closed: Set<UInt32>, outNodes: [Int], inNodes: [Int]) -> RouteError {
        var first: [(Int, Block)] = [], text: [String] = []
        for (nodes, forward, what) in [(outNodes, true, "the origin can only be left over"), (inNodes, false, "the destination can only be reached over")] {
            guard let rim = vf.rim(nodes, forward: forward, closed: { closed.contains($0) }) else { continue }
            let ways = Set(rim.map { graph.wayId(Int($0)) })
            // the road of the car route when it is on the rim, else any on it
            guard let b = (forward ? hit.first { ways.contains(graph.wayId($0.0)) } : hit.last { ways.contains(graph.wayId($0.0)) })
                    ?? rim.lazy.compactMap({ e in vehBlocks[e].map { (Int(e), $0) } }).first else { continue }
            first.append(b); text.append("\(what) \(roadName(b.0) ?? "an unnamed road"): \(b.1.text)")
        }
        if text.isEmpty, let b = hit.first { text = ["the first on the way is \(roadName(b.0) ?? "an unnamed road"): \(b.1.text)"] }
        var seen = Set<UInt64>()
        let list = (first + hit).filter { seen.insert(graph.wayId($0.0)).inserted }.prefix(5)
        return RouteError(code: "no_legal_route", message: "every route breaks this vehicle's limits; " + text.joined(separator: "; "),
                          blocking: list.map { Blocking(osm_way_id: graph.wayId($0.0), limit: $0.1.limit, value: $0.1.value, vehicle_value: $0.1.vehicle, location: start(of: $0.0)) })
    }

    // MARK: response

    func build(_ r: SearchResult, _ sf: [Int: Double], _ ef: [Int: Double], _ so: Snap, _ sd: Snap, units: String, costs: EdgeCosts?,
               turns: IntersectionModel? = nil, vf: VehicleFilter) -> Route {
        let g = graph
        // Pieces: (edge, polyline, fraction of the edge used); turn costs (ms) charged into each piece.
        var pieces: [(e: Int, pts: [LL], part: Double)] = [], turnMs: [Int64] = []
        let tc = turns?.pathTurns(r.edges) ?? r.edges.map { _ in 0 }
        for (i, e) in r.edges.enumerated() {
            let a = i == 0 ? sf[e] ?? 0 : 0, b = i == r.edges.count - 1 ? ef[e] ?? 1 : 1
            pieces.append((e, cut(g.shape(e), a, b), max(b - a, 0)))
            // An end delay (TurnCosts.swift) counts in full on a partial edge that reaches the end, and not at all otherwise.
            let d = costs?.endDelayMs[e].map { Int64($0) } ?? 0
            turnMs.append(tc[i] + (d == 0 ? 0 : (costs!.reachesEnd(b) ? d : 0) - Int64((Double(d) * max(b - a, 0)).rounded())))
        }
        if pieces.count > 1 {  // zero-length ends from snapping on a node; the turn into a dropped piece stays with a kept one
            var kp: [(e: Int, pts: [LL], part: Double)] = [], kt: [Int64] = [], carry: Int64 = 0
            for (p, t) in zip(pieces, turnMs) {
                if p.part == 0 { if kt.isEmpty { carry += t } else { kt[kt.count - 1] += t }; continue }
                kp.append(p); kt.append(t + carry); carry = 0
            }
            pieces = kp; turnMs = kt
        }
        if pieces.isEmpty { pieces = [(so.edge, [so.point, sd.point], 0)]; turnMs = [0] }  // both points on one junction
        var coords: [LL] = [], startIdx: [Int] = []
        for p in pieces {
            startIdx.append(max(coords.count - 1, 0))
            for (k, pt) in p.pts.enumerated() where !(k == 0 && !coords.isEmpty) { coords.append(pt) }
        }
        func C(_ p: LL) -> Coordinate { Coordinate(lat: (p.lat * 1e6).rounded() / 1e6, lon: (p.lon * 1e6).rounded() / 1e6) }
        var mans = maneuvers(g, pieces, startIdx, coords, costs: costs, turnMs: turnMs, partly: partlyLoaded)
        let hard = turns.map { hardTurns($0, edges: pieces.map(\.e), startIdx: startIdx, coords: coords, &mans) }  // ND-5
        var warnings: [Warning] = []
        for (s, what) in [(so, "Origin"), (sd, "Destination")] where s.dist > 100 {
            warnings.append(Warning(code: "far_snap", message: "\(what) snapped \(Int(s.dist)) m away to the nearest road",
                                    location: C(s.point), maneuver_index: nil, osm_way_id: g.wayId(s.edge)))
        }
        let dist = pieces.reduce(0.0) { $0 + g.lengthM($1.e) * $1.part }
        let a0 = pieces[0].e == r.edges.first ? sf[pieces[0].e] ?? 0 : 0
        let (limits, feats) = roadInfo(pieces, a0, vf)
        let traps = laneTraps(g, mans, pieces, startIdx)
        return Route(distance_m: (dist * 10).rounded() / 10, duration_s: Double(r.costMs) / 1000,
                     geometry: LineString(coordinates: coords.map { [($0.lon * 1e6).rounded() / 1e6, ($0.lat * 1e6).rounded() / 1e6] }),
                     snapped_origin: C(so.point), snapped_destination: C(sd.point), maneuvers: mans, warnings: warnings,
                     speed_limits: limits, road_features: feats, edge_ids: pieces.map(\.e), start_offset_m: (a0 * g.lengthM(pieces[0].e) * 100).rounded() / 100,
                     lane_moments: startAfterTraps(laneMoments(mans, reach: laneReach(g, mans, pieces, startIdx)), mans, traps),
                     lane_traps: traps, tolls: tollInfo(pieces), hard_turns: hard)
    }
}
