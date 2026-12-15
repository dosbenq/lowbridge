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

    init(_ g: Graph) {
        var la0 = 90.0, lo0 = 180.0, la1 = -90.0, lo1 = -180.0
        for u in 0..<g.nodeCount { let p = g.coord(node: u); la0 = min(la0, p.lat); lo0 = min(lo0, p.lon); la1 = max(la1, p.lat); lo1 = max(lo1, p.lon) }
        minLat = la0 - Self.cell; minLon = lo0 - Self.cell
        rows = Int((la1 - minLat) / Self.cell) + 2; cols = Int((lo1 - minLon) / Self.cell) + 2
        // Two passes (count, then fill) over each edge's distinct cells.
        let cols = cols, la = minLat, lo = minLon
        var f = [UInt32](repeating: 0, count: rows * cols + 1), cellsOf: [Int] = []
        func cells(_ e: Int) {  // cells of the points and of steps along long segments
            cellsOf.removeAll(keepingCapacity: true)
            func add(_ lat: Double, _ lon: Double) {
                let k = Self.key((lat, lon), la, lo, cols)
                if !cellsOf.contains(k) { cellsOf.append(k) }
            }
            let pts = g.shape(e)
            add(pts[0].lat, pts[0].lon)
            for i in 1..<pts.count {
                let (a, b) = (pts[i - 1], pts[i])
                let steps = Int(max(abs(b.lat - a.lat), abs(b.lon - a.lon)) / (Self.cell / 2)) + 1
                for s in 1...steps { let t = Double(s) / Double(steps); add(a.lat + t * (b.lat - a.lat), a.lon + t * (b.lon - a.lon)) }
            }
        }
        for e in 0..<g.edgeCount { cells(e); for k in cellsOf { f[k + 1] += 1 } }
        for i in 0..<(rows * cols) { f[i + 1] += f[i] }
        var fill = f, it = [UInt32](repeating: 0, count: Int(f.last!))
        for e in 0..<g.edgeCount { cells(e); for k in cellsOf { it[Int(fill[k])] = UInt32(e); fill[k] += 1 } }
        first = f; items = it
    }
    static func key(_ p: LL, _ la: Double, _ lo: Double, _ cols: Int) -> Int {
        Int((p.lat - la) / cell) * cols + Int((p.lon - lo) / cell)
    }
    /// Candidate edges in the 3x3 cells around p (covers at least ~900 m in North Carolina).
    func near(_ p: LL) -> [Int] {
        let r = Int((p.lat - minLat) / Self.cell), c = Int((p.lon - minLon) / Self.cell)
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
    lazy var snapIndex = SnapIndex(graph)
    let info: GraphInfo
    let bbox: [Double]?
    public internal(set) var model: CostModel?     // nil when no (valid) speeds file: "learned" falls back to speed limits
    var usedModel = "base"    // cost model of the last request, reported in meta.cost_model
    /// Edges with a vehicle restriction or conditionals (flag bits 8 / 9), found on first use.
    lazy var limitEdges: [UInt32] = (0..<graph.edgeCount).filter { graph.flags($0) & 768 != 0 }.map(UInt32.init)
    lazy var condEdges: [UInt32] = limitEdges.filter { graph.flags(Int($0)) & 512 != 0 }

    public init(graphPath: String, speedsPath: String? = nil) throws {
        let g = try Graph(path: graphPath)
        graph = g
        model = speedsPath.flatMap { try? CostModel(path: $0, graph: g) }
        router = Router(graph: graph)
        let m = graph.metadata
        info = GraphInfo(region: m["region"] as? String ?? "", osm_timestamp: m["osm_timestamp"] as? String ?? "",
                         built_at: m["built_at"] as? String ?? "")
        bbox = (m["bbox"] as? [NSNumber])?.map { $0.doubleValue }
    }

    /// Build the snap index now instead of on the first request.
    public func prepare() { _ = snapIndex; _ = condEdges }

    func snap(_ c: Coordinate, _ o: SearchOptions) -> Snap? {
        let p: LL = (c.lat, c.lon)
        let cosLat = cos(c.lat * .pi / 180), q = xy(p, cosLat)
        var best: Snap?
        for e in snapIndex.near(p) {
            let f = graph.flags(e)
            if (o.avoidTolls && f & EdgeFlag.toll != 0) || (o.avoidFerries && f & EdgeFlag.ferry != 0) || o.blocked.contains(UInt32(e)) { continue }
            let pts = graph.shape(e)
            var along = 0.0, bestHere: (d: Double, at: Double, pt: LL)?
            for i in 1..<pts.count {
                let a = xy(pts[i - 1], cosLat), b = xy(pts[i], cosLat)
                let dx = b.x - a.x, dy = b.y - a.y, len2 = dx * dx + dy * dy
                let t = len2 > 0 ? min(max(((q.x - a.x) * dx + (q.y - a.y) * dy) / len2, 0), 1) : 0
                let px = a.x + t * dx, py = a.y + t * dy
                let d = ((q.x - px) * (q.x - px) + (q.y - py) * (q.y - py)).squareRoot()
                let segLen = len2.squareRoot()
                if bestHere == nil || d < bestHere!.d {
                    bestHere = (d, along + t * segLen, (pts[i - 1].lat + t * (pts[i].lat - pts[i - 1].lat),
                                                        pts[i - 1].lon + t * (pts[i].lon - pts[i - 1].lon)))
                }
                along += segLen
            }
            if let h = bestHere, h.d <= 500, best == nil || h.d < best!.dist {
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

    public func route(_ req: RouteRequest) -> RouteResponse {
        let t0 = DispatchTime.now().uptimeNanoseconds
        var resp: RouteResponse
        usedModel = "base"
        do { resp = RouteResponse(status: "ok", route: try compute(req), meta: Meta(graph: info, compute_ms: 0)) }
        catch let e as RouteError { resp = RouteResponse(status: "error", error: e, meta: Meta(graph: info, compute_ms: 0)) }
        catch { resp = RouteResponse(status: "error", error: RouteError(code: "internal", message: "\(error)"), meta: Meta(graph: info, compute_ms: 0)) }
        resp.meta.cost_model = usedModel
        resp.meta.compute_ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        return resp
    }

    func compute(_ req: RouteRequest) throws -> Route {
        func bad(_ m: String) -> RouteError { RouteError(code: "invalid_request", message: m) }
        for c in [req.origin, req.destination] where !(-90...90).contains(c.lat) || !(-180...180).contains(c.lon) {
            throw bad("coordinate out of range")
        }
        if let v = req.vehicle, [v.height_m, v.width_m, v.length_m, v.weight_kg, v.axle_load_kg, v.axles.map(Double.init)].contains(where: { ($0 ?? 0) < 0 }) {
            throw bad("negative vehicle dimension")
        }
        var departure = Date()
        if let t = req.departure_time {
            guard let d = ISO8601DateFormatter().date(from: t) else { throw bad("bad departure_time") }
            departure = d
        }
        let opt = req.options
        let cm = opt?.cost_model ?? "base"
        if !["base", "speed_limit", "learned"].contains(cm) { throw RouteError(code: "unsupported_option", message: "cost_model \(cm)") }
        if let l = opt?.language, l != "en-US" { throw RouteError(code: "unsupported_option", message: "language \(l)") }
        if let u = opt?.units, u != "imperial" && u != "metric" { throw RouteError(code: "unsupported_option", message: "units \(u)") }
        if let b = bbox, b.count == 4 {
            for c in [req.origin, req.destination] where c.lon < b[0] || c.lat < b[1] || c.lon > b[2] || c.lat > b[3] {
                throw RouteError(code: "out_of_region", message: "point outside the graph bbox")
            }
        }
        var o = SearchOptions()
        var fallback: Warning? = nil
        if cm == "learned" {
            if let m = model {
                o.costs = m.costs(departure: req.departure_time.flatMap { ISO8601DateFormatter().date(from: $0) })
                usedModel = "learned"
            } else {
                fallback = Warning(code: "cost_model_fallback", message: "no speeds file loaded; used speed-limit costs")
            }
        }
        o.hgv = req.vehicle?.hgv ?? false
        o.avoidTolls = opt?.avoid_tolls ?? false; o.avoidFerries = opt?.avoid_ferries ?? false
        // Vehicle filter: `o` closes what this vehicle may not use at the departure time; `free` ignores that, for the detour comparison.
        let vf = VehicleFilter(graph, req.vehicle, at: departure)
        let vehBlocks = vf.blocks(req.vehicle == nil ? condEdges : limitEdges)
        o.blocked = Set(vehBlocks.keys); o.inactiveRestrictions = vf.inactiveRestrictions()
        guard let so = snap(req.origin, o), let sd = snap(req.destination, o) else {
            throw RouteError(code: "no_road_nearby", message: "no routable edge within 500 m")
        }
        // Destination-only roads stay open only at the two ends (VehicleAccess.swift); `free` keeps them closed too.
        let sides = { (s: Snap) in [s.edge] + (self.graph.twin(s.edge).map { [$0] } ?? []) }
        let destClosed = vf.closedDestinationOnly(limitEdges, origin: sides(so), destination: sides(sd))
        var free = o
        free.blocked = destClosed
        o.blocked.formUnion(destClosed)
        // Seeds: the snapped edge and its twin. Forward cost = rest of the edge after the point,
        // backward cost = the part of the edge before the point.
        var fs: [(Int, Int32)] = [], bs: [(Int, Int32)] = [], startFrac: [Int: Double] = [:], endFrac: [Int: Double] = [:]
        func ms(_ e: Int, _ f: Double) -> Int32 { Int32((Double(o.costs?.wt[e] ?? graph.weightMs(e)) * f).rounded()) }
        let oe = [(so.edge, so.frac)] + (graph.twin(so.edge).map { [($0, 1 - so.frac)] } ?? [])
        let de = [(sd.edge, sd.frac)] + (graph.twin(sd.edge).map { [($0, 1 - sd.frac)] } ?? [])
        for (e, f) in oe { fs.append((e, ms(e, 1 - f))); startFrac[e] = f }
        for (e, f) in de { bs.append((e, ms(e, f))); endFrac[e] = f }
        // A point on a junction (within 1 m of an edge end) may leave or arrive over any of its edges.
        func ends(_ sn: Snap) -> [Int] {
            let l = graph.lengthM(sn.edge)
            return (l * sn.frac < 1 ? [graph.source(sn.edge)] : []) + (l * (1 - sn.frac) < 1 ? [graph.target(sn.edge)] : [])
        }
        func run(_ o: SearchOptions) -> SearchResult? {
            var r = router.search(fromEdges: fs, toEdges: bs, fromNodes: ends(so), toNodes: ends(sd), o)
            // Both points on one edge, destination ahead of the origin: drive along it.
            for (e, f) in oe { if let g = endFrac[e], g >= f, ms(e, g - f) < r?.costMs ?? .max, !o.blocked.contains(UInt32(e)) {
                r = SearchResult(costMs: ms(e, g - f), edges: [e], settled: r?.settled ?? 0) } }
            return r
        }
        // Search without the filter first. If its route avoids every closed edge it is also the vehicle's best route
        // (one search); else the closed edges it uses explain the detour, and the real search follows.
        var r = vehBlocks.isEmpty ? run(o) : run(free)
        var hit: [(Int, Block)] = []
        if !vehBlocks.isEmpty, let c = r {
            var seen = Set<UInt64>()
            for e in c.edges { if let b = vehBlocks[UInt32(e)], seen.insert(graph.wayId(e)).inserted { hit.append((e, b)) } }
            if !hit.isEmpty { r = run(o) }
        }
        guard let r else {
            if hit.isEmpty {
                var u = o; u.blocked.subtract(destClosed)
                if !destClosed.isEmpty && run(u) != nil { throw RouteError(code: "no_legal_route", message: "every route passes through a destination-only road") }
                throw RouteError(code: "no_route", message: "origin and destination are not connected")
            }
            throw RouteError(code: "no_legal_route", message: "every route breaks this vehicle's limits",
                             blocking: hit.prefix(5).map { Blocking(osm_way_id: graph.wayId($0.0), limit: $0.1.limit, value: $0.1.value, vehicle_value: $0.1.vehicle) })
        }
        let warn = hit.map { (e, b) -> Warning in
            let l = graph.label(e), name = l.name.isEmpty ? (l.ref.isEmpty ? "way \(graph.wayId(e))" : l.ref) : l.name
            let p = graph.coord(node: graph.source(e))
            return Warning(code: b.missing != nil ? "unverified_limits" : b.assumed ? "conditional_assumed" : "restriction_detour",
                           message: "Avoids \(name): " + b.text, location: Coordinate(lat: p.lat, lon: p.lon), maneuver_index: nil, osm_way_id: graph.wayId(e))
        }
        var route = build(r, startFrac, endFrac, so, sd, units: opt?.units ?? "imperial", costs: o.costs)
        if let c = o.costs { route.duration_s = ((route.duration_s + c.tripConstantS) * 1000).rounded() / 1000 }  // per-trip constant, see speeds.md
        let dest = [(so, "origin", req.origin), (sd, "destination", req.destination)].filter { vf.destinationOnly($0.0.edge) }.map {
            Warning(code: "destination_only", message: "Your \($0.1) is on a destination-only road", location: $0.2, maneuver_index: nil, osm_way_id: graph.wayId($0.0.edge)) }
        route.warnings += warn + dest + vf.windowWarnings(r.edges, departure: departure, durationS: route.duration_s) + (fallback.map { [$0] } ?? [])
        return route
    }

    // MARK: response

    func build(_ r: SearchResult, _ sf: [Int: Double], _ ef: [Int: Double], _ so: Snap, _ sd: Snap, units: String, costs: EdgeCosts?) -> Route {
        let g = graph
        // Pieces: (edge, polyline, fraction of the edge used).
        var pieces: [(e: Int, pts: [LL], part: Double)] = []
        for (i, e) in r.edges.enumerated() {
            let a = i == 0 ? sf[e] ?? 0 : 0, b = i == r.edges.count - 1 ? ef[e] ?? 1 : 1
            pieces.append((e, cut(g.shape(e), a, b), max(b - a, 0)))
        }
        if pieces.count > 1 { pieces.removeAll { $0.part == 0 } }  // zero-length ends from snapping on a node
        if pieces.isEmpty { pieces = [(so.edge, [so.point, sd.point], 0)] }  // both points on one junction
        var coords: [LL] = [], startIdx: [Int] = []
        for p in pieces {
            startIdx.append(max(coords.count - 1, 0))
            for (k, pt) in p.pts.enumerated() where !(k == 0 && !coords.isEmpty) { coords.append(pt) }
        }
        func C(_ p: LL) -> Coordinate { Coordinate(lat: (p.lat * 1e6).rounded() / 1e6, lon: (p.lon * 1e6).rounded() / 1e6) }
        func lastBearing(_ pts: [LL]) -> Double { pts.count > 1 ? bearing(pts[pts.count - 2], pts[pts.count - 1]) : 0 }
        func firstBearing(_ pts: [LL]) -> Double { pts.count > 1 ? bearing(pts[0], pts[1]) : 0 }
        func mk(_ type: String, _ mod: String?, _ i: Int, _ before: Double, _ after: Double, _ e: Int?) -> Maneuver {
            let l = e.map { g.label($0) } ?? (name: "", ref: "", destination: "", exitRef: "")
            let idx = i < startIdx.count ? startIdx[i] : coords.count - 1
            return Maneuver(type: type, modifier: mod, location: C(coords[idx]), geometry_index: idx,
                            bearing_before_deg: before, bearing_after_deg: after, distance_m: 0, duration_s: 0,
                            street_name: l.name, ref: l.ref, destination: l.destination,
                            exit_ref: type == "off_ramp" ? l.exitRef : "", roundabout_exit: nil, instruction: "", lane_guidance: nil)
        }
        var mans = [mk("depart", nil, 0, 0, firstBearing(pieces[0].pts), pieces[0].e)]
        var inRoundabout: Int? = nil  // index of the open roundabout maneuver
        for i in 0..<pieces.count {
            let e = pieces[i].e
            if i > 0 {
                let a = pieces[i - 1].e, fa = g.flags(a), fb = g.flags(e)
                let before = lastBearing(pieces[i - 1].pts), after = firstBearing(pieces[i].pts)
                var turn = after - before
                if turn > 180 { turn -= 360 } else if turn <= -180 { turn += 360 }
                let v = g.target(a)
                // Other ways out of the junction (not the one taken, not straight back).
                let alts = g.outEdges(v).filter { $0 != e && g.target($0) != g.source(a) }
                let altTurns = alts.map { k -> Double in
                    var t = firstBearing(g.shape(k)) - before
                    if t > 180 { t -= 360 } else if t <= -180 { t += 360 }
                    return t
                }
                let rbA = fa & EdgeFlag.roundabout != 0, rbB = fb & EdgeFlag.roundabout != 0
                let lkA = fa & EdgeFlag.link != 0, lkB = fb & EdgeFlag.link != 0
                let la = g.label(a), lb = g.label(e)
                let refsA = Set(la.ref.split(separator: ";")), refsB = Set(lb.ref.split(separator: ";"))
                let sameRoad = (!la.name.isEmpty && la.name == lb.name) || !refsA.isDisjoint(with: refsB)
                    || (la.name + la.ref + lb.name + lb.ref).isEmpty
                let mod = modifier(turn)
                var type: String? = nil
                if rbA && rbB {
                    if let k = inRoundabout { mans[k].roundabout_exit! += alts.filter { g.flags($0) & EdgeFlag.roundabout == 0 }.count }
                } else if rbA {
                    if let k = inRoundabout {  // exit: count it and name the road taken out
                        mans[k].roundabout_exit! += 1
                        (mans[k].street_name, mans[k].ref, mans[k].destination) = (lb.name, lb.ref, lb.destination)
                    }
                    inRoundabout = nil
                } else if rbB {
                    type = "roundabout"
                } else if mod == "uturn" {
                    type = "u_turn"
                } else if !lkA && lkB {
                    type = g.roadClass(a) <= 1 ? "off_ramp" : "on_ramp"
                } else if lkA && !lkB {
                    type = g.roadClass(e) <= 1 ? "merge" : (abs(turn) < 20 ? "continue" : "turn")
                } else if abs(turn) < 45 && altTurns.contains(where: { abs($0) < 45 }) {
                    // Staying on the road past a ramp is silent; a real split (I-40 / I-85) is a keep.
                    let onlyRamps = zip(alts, altTurns).allSatisfy { abs($1) >= 45 || g.flags($0) & EdgeFlag.link != 0 }
                    type = lkA ? "fork" : (sameRoad && abs(turn) < 20 && onlyRamps ? nil : "keep")
                } else if lkA {
                    type = nil
                } else if sameRoad {
                    type = alts.isEmpty || abs(turn) < 45 ? nil : "turn"
                } else {
                    type = abs(turn) < 20 ? "continue" : "turn"
                }
                if let t = type {
                    var m = mk(t, mod, i, before, after, e)
                    if t == "keep" || t == "fork" { m.modifier = turn < 0 ? "slight_left" : "slight_right" }
                    if t == "roundabout" { m.roundabout_exit = 0; inRoundabout = mans.count }
                    mans.append(m)
                }
            }
            let part = pieces[i].part
            mans[mans.count - 1].distance_m += g.lengthM(e) * part
            mans[mans.count - 1].duration_s += Double(costs?.wt[e] ?? g.weightMs(e)) * part / 1000
        }
        mans.append(mk("arrive", nil, pieces.count, lastBearing(pieces.last!.pts), 0, nil))
        for k in mans.indices {
            mans[k].distance_m = (mans[k].distance_m * 10).rounded() / 10
            mans[k].duration_s = (mans[k].duration_s * 10).rounded() / 10
            mans[k].instruction = instruction(mans[k])
        }
        var warnings: [Warning] = []
        for (s, what) in [(so, "Origin"), (sd, "Destination")] where s.dist > 100 {
            warnings.append(Warning(code: "far_snap", message: "\(what) snapped \(Int(s.dist)) m away to the nearest road",
                                    location: C(s.point), maneuver_index: nil, osm_way_id: g.wayId(s.edge)))
        }
        let dist = pieces.reduce(0.0) { $0 + g.lengthM($1.e) * $1.part }
        return Route(distance_m: (dist * 10).rounded() / 10, duration_s: Double(r.costMs) / 1000,
                     geometry: LineString(coordinates: coords.map { [($0.lon * 1e6).rounded() / 1e6, ($0.lat * 1e6).rounded() / 1e6] }),
                     snapped_origin: C(so.point), snapped_destination: C(sd.point), maneuvers: mans, warnings: warnings)
    }
}

func modifier(_ t: Double) -> String {
    let a = abs(t), side = t < 0 ? "left" : "right"
    if a < 20 { return "straight" }
    if a < 60 { return "slight_" + side }
    if a < 140 { return side }
    if a < 170 { return "sharp_" + side }
    return "uturn"
}

func instruction(_ m: Maneuver) -> String {
    let road = !m.street_name.isEmpty ? m.street_name : m.ref
    let onto = road.isEmpty ? "" : " onto \(road)"
    let dir = (m.modifier ?? "straight").replacingOccurrences(of: "_", with: " ")
    switch m.type {
    case "depart":
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        let c = names[Int((m.bearing_after_deg + 22.5) / 45) % 8]
        return "Head \(c)" + (road.isEmpty ? "" : " on \(road)")
    case "arrive": return "You have arrived"
    case "u_turn": return "Make a U-turn" + onto
    case "continue": return "Continue" + onto
    case "turn": return "Turn \(dir)" + onto
    case "keep", "fork": return "Keep \(m.modifier == "slight_left" ? "left" : "right")" + onto
    case "merge": return "Merge" + onto
    case "on_ramp": return "Take the ramp" + (m.destination.isEmpty ? onto : " toward \(m.destination)")
    case "off_ramp": return (m.exit_ref.isEmpty ? "Take the exit" : "Take exit \(m.exit_ref)") + (m.destination.isEmpty ? "" : " toward \(m.destination)")
    case "roundabout":
        let n = m.roundabout_exit ?? 1, sfx = n % 10 == 1 && n != 11 ? "st" : n % 10 == 2 && n != 12 ? "nd" : n % 10 == 3 && n != 13 ? "rd" : "th"
        return "At the roundabout, take the \(n)\(sfx) exit" + onto
    default: return "Continue" + onto
    }
}
