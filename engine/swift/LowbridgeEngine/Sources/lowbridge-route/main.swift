// lowbridge-route: answer a route.md request, or benchmark node-to-node / full routes.
//   lowbridge-route route <graph> <request.json|->
//   lowbridge-route bench <graph> <pairs.csv> <out.csv> [--no-restrictions] [--full [--vehicle <height_m>,<weight_kg> (hgv)] [--departure <iso8601>]]
//     [--alternatives n]: with --full, also route each pair with n alternatives (LB-050) and add route count, compute
//     time, time ratio and largest shared fraction (from the geometry) per pair
//   lowbridge-route preempt <graph> [--cancel] [--runs n]: #155. Like the app: a serial queue runs the long-trip alternatives request
//     (Asheville to Wilmington); a reroute is queued at several offsets into it; prints the time from the reroute request to its
//     start on the queue. --cancel: the request also cancels the alternatives, as the app does now.
//   lowbridge-route batch <graph> <requests.jsonl> <responses.jsonl>: one route.md request per line in, one response per line out, same order
//     (LB-192: scripts/rq/compare.py; one process and one snap index for all the trips)
//   lowbridge-route serve <graph>: like batch, but reads requests from stdin until it closes and answers each at once (LB-194 compare page)
//   lowbridge-route snap <graph> <outdir> <sketch.json>... [--spacing m] [--corridor m] [--pass m] [--lag m] [--dev m] [--uturn m] [--no-relax]
//     [--time-limit s] [--attempt-limit s] [--max-states n] [--no-astar]  (PL-2b: whole-snap and per-attempt limits, state cap per attempt, plain Dijkstra)
//     PL-2: snap each hand-drawn sketch (lowbridge.sketch.v1) to roads; writes <outdir>/<name>.route.json and prints one JSON line per sketch
//   lowbridge-route info <graph> [--crc]
//   lowbridge-route compare <graph> <pairs.csv> <out.csv> --speeds <speed_factors.json> [--depart ISO8601]
// Any command takes --speeds <file> to enable cost_model "learned" (see docs/interfaces/speeds.md), and --intersection-costs <file>
// to replace the turn and intersection constants (JSON, any subset of IntersectionParams; LB-197 tuning). bench --full takes
// --no-intersections to send options.intersection_costs: false (the default is on, #198).
// pairs.csv columns: idx,s,t,s_lat,s_lon,t_lat,t_lon (scripts/m1/lb-011/pairs.py).
import Foundation
import LowbridgeEngine

/// FNV-1a over every route's duration, distance, geometry and maneuver count: equal signatures, equal routes (#148 before/after check).
func sig(_ rs: [Route]) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    func mix(_ x: UInt64) { for i in 0..<8 { h = (h ^ ((x >> (8 * UInt64(i))) & 255)) &* 0x100000001b3 } }
    for r in rs {
        mix(r.duration_s.bitPattern); mix(r.distance_m.bitPattern); mix(UInt64(r.maneuvers.count)); mix(UInt64(r.warnings.count))
        for c in r.geometry.coordinates { mix(c[0].bitPattern); mix(c[1].bitPattern) }
    }
    return h
}

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
let a = CommandLine.arguments
guard a.count >= 3 else { print("usage: lowbridge-route route|bench|info <graph> ..."); exit(2) }
let t0 = now()
let engine: Engine
let speeds = a.firstIndex(of: "--speeds").map { a[$0 + 1] }
do {
    let ip = try a.firstIndex(of: "--intersection-costs").map { try IntersectionParams.load(path: a[$0 + 1]) } ?? IntersectionParams()
    engine = try Engine(graphPath: a[2], speedsPath: speeds, intersectionParams: ip)
} catch { print("load failed: \(error)"); exit(1) }
let loadMs = Double(now() - t0) / 1e6

switch a[1] {
case "info":
    let g = engine.graph, s = g.restrictionStats
    print("nodes=\(g.nodeCount) edges=\(g.edgeCount) load_ms=\(String(format: "%.1f", loadMs))")
    print("turn_restrictions=\(s.total) via_way=\(s.viaWay) hgv_only=\(s.hgvOnly) conditional=\(s.conditional)")
    if a.contains("--intersections") {  // also builds the model, so its time and size are shown
        let t2 = now(), m = engine.intersections, st = m.stats
        print(String(format: "intersection_model_ms=%.1f", Double(now() - t2) / 1e6) + " right_hand=\(m.rightHand) junctions=\(st.junctions) signal_edges=\(st.signals) stop_edges=\(st.stops) urban_edges=\(st.urbanEdges)")
        print(String(format: "vmax_kmh base=%.1f graph=%.1f", m.vmaxKmh(m.baseCostsPublic), m.vmaxKmh(nil)))
    }
    let t1 = now(); engine.prepare()
    print("snap_index_ms=\(String(format: "%.1f", Double(now() - t1) / 1e6))")
    if a.contains("--crc") {
        do { _ = try Graph(path: a[2], verifyCRC: true); print("crc ok") } catch { print("crc: \(error)"); exit(1) }
    }
case "route":
    let data = a.count > 3 && a[3] != "-" ? FileManager.default.contents(atPath: a[3])! : FileHandle.standardInput.readDataToEndOfFile()
    FileHandle.standardOutput.write(engine.route(json: data))
    print("")
case "bench":
    let full = a.contains("--full")
    func opt(_ k: String) -> String? { a.firstIndex(of: k).map { a[$0 + 1] } }
    let veh = opt("--vehicle").map { s -> Vehicle in
        let p = s.split(separator: ",").map { Double($0)! }; return Vehicle(height_m: p[0], weight_kg: p[1], hgv: true) }
    var o = SearchOptions(); o.turnRestrictions = !a.contains("--no-restrictions")
    if !a.contains("--no-intersections") && !a.contains("--full") { o.turns = engine.intersections; o.costs = engine.intersections.baseCostsPublic }
    let rows = try! String(contentsOfFile: a[3], encoding: .utf8).split(separator: "\n").dropFirst()
        .map { $0.split(separator: ",").map(String.init) }
    if full { engine.prepare() }
    let router = Router(graph: engine.graph)
    let alts = opt("--alternatives").flatMap { Int($0) }
    var out = full ? "idx,s,t,status,duration_ms,distance_m,maneuvers,warnings,compute_ns" + (alts != nil ? ",alternatives,alt_compute_ns,max_time_ratio,max_shared,added_s,routes_sig" : "") + "\n" : "idx,s,t,dist_ms,settled,edges,query_ns\n"
    var times: [Double] = []
    for r in rows {
        let (s, t) = (Int(r[1])!, Int(r[2])!)
        let q0 = now()
        if full {
            var req = RouteRequest(origin: Coordinate(lat: Double(r[3])!, lon: Double(r[4])!),
                                   destination: Coordinate(lat: Double(r[5])!, lon: Double(r[6])!))
            req.vehicle = veh; req.departure_time = opt("--departure")
            if a.contains("--no-intersections") { req.options = RouteOptions(intersection_costs: false) }
            let resp = engine.route(req)
            let dt = now() - q0
            let rt = resp.route
            out += "\(r[0]),\(s),\(t),\(resp.error?.code ?? "ok"),\(rt.map { Int(($0.duration_s * 1000).rounded()) } ?? -1),\(rt?.distance_m ?? -1),\(rt?.maneuvers.count ?? 0),\(rt?.warnings.count ?? 0),\(dt)"
            if let n = alts {
                req.options = req.options ?? RouteOptions(); req.options?.alternatives = n
                let q1 = now(), ra = engine.route(req), dta = now() - q1
                let rs = ra.routes ?? []
                // Shared fraction of two routes: length of geometry segments they have in common over the shorter route.
                func segs(_ r: Route) -> [String: Double] {
                    let c = r.geometry.coordinates
                    var d: [String: Double] = [:]
                    for i in 1..<max(c.count, 1) { d["\(c[i - 1])\(c[i])"] = hypot((c[i][0] - c[i - 1][0]) * cos(c[i][1] * .pi / 180), c[i][1] - c[i - 1][1]) * 111_195 }
                    return d
                }
                let sg = rs.map(segs), len = sg.map { $0.values.reduce(0, +) }
                var share = 0.0, ratio = 0.0
                for i in rs.indices.dropFirst() {
                    ratio = max(ratio, rs[i].duration_s / rs[0].duration_s)
                    for j in 0..<i { share = max(share, sg[i].reduce(0) { sg[j][$1.key] != nil ? $0 + $1.value : $0 } / max(min(len[i], len[j]), 1)) }
                }
                out += ",\(max(rs.count - 1, 0)),\(dta),\(ratio),\(share),\(rs.dropFirst().map { String(format: "%.0f", $0.duration_s - rs[0].duration_s) }.joined(separator: ";")),\(String(sig(rs), radix: 16))"
            }
            out += "\n"
            times.append(Double(dt) / 1e6)
        } else {
            let res = router.route(from: s, to: t, o)
            let dt = now() - q0
            out += "\(r[0]),\(s),\(t),\(res.map { String($0.costMs) } ?? "inf"),\(res?.settled ?? 0),\(res?.edges.count ?? 0),\(dt)\n"
            times.append(Double(dt) / 1e6)
        }
    }
    try! out.write(toFile: a[4], atomically: true, encoding: .utf8)
    let srt = times.sorted()
    func pct(_ p: Double) -> Double { srt[min(srt.count - 1, Int(Double(srt.count) * p))] }
    print(String(format: "load_ms=%.1f n=%d median_ms=%.2f p90_ms=%.2f mean_ms=%.2f max_ms=%.2f",
                 loadMs, srt.count, pct(0.5), pct(0.9), srt.reduce(0, +) / Double(max(srt.count, 1)), srt.last ?? 0))
case "batch":
    engine.prepare()
    let lines = try! String(contentsOfFile: a[3], encoding: .utf8).split(separator: "\n")
    var out = Data()
    for l in lines { out.append(engine.route(json: Data(l.utf8))); out.append(10) }
    try! out.write(to: URL(fileURLWithPath: a[4]))
case "serve":  // LB-194: stay up; one route.md request per stdin line, one response per stdout line (graph and snap index load once)
    engine.prepare()
    while let l = readLine() {
        var o = engine.route(json: Data(l.utf8)); o.append(10)
        FileHandle.standardOutput.write(o)
    }
case "snap":
    let t1 = now(); engine.prepare()
    let prepMs = Double(now() - t1) / 1e6
    var p = SketchSnapParams()
    var files: [String] = []
    var k = 4
    while k < a.count {
        func num() -> Double { k += 1; return Double(a[k])! }
        switch a[k] {
        case "--spacing": p.anchorSpacing_m = num()
        case "--corridor": p.corridor_m = num()
        case "--pass": p.pass_m = num()
        case "--lag": p.lag_m = num()
        case "--dev": p.dev_m = num()
        case "--uturn": p.uTurn_m = num()
        case "--no-relax": p.relax = [1]
        case "--time-limit": p.timeLimit_s = num()
        case "--attempt-limit": p.attemptLimit_s = num()
        case "--max-states": p.attemptMaxStates = Int(num())
        case "--no-astar": p.astar = false
        default: files.append(a[k])
        }
        k += 1
    }
    try! FileManager.default.createDirectory(atPath: a[3], withIntermediateDirectories: true)
    for f in files {
        let doc = try! JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: f)!) as! [String: Any]
        let name = doc["name"] as? String ?? URL(fileURLWithPath: f).deletingPathExtension().lastPathComponent
        let pts = (doc["points"] as! [[NSNumber]]).map { $0.map { $0.doubleValue } }
        let q0 = now()
        let r = engine.snapSketch(pts, params: p)
        let ms = Double(now() - q0) / 1e6
        let meta0: [String: Any] = ["snap_ms": (ms * 10).rounded() / 10, "load_ms": (loadMs * 10).rounded() / 10, "prepare_ms": (prepMs * 10).rounded() / 10,
            "anchors": r.anchors, "relax_level": r.relaxLevel, "states": r.states, "route_length_m": r.routeLength_m.rounded(),
            "floor_max_m": r.floorMax_m.rounded(), "floor_p95_m": r.floorP95_m.rounded(), "floor_mean_m": r.floorMean_m.rounded(), "timed_out": r.timedOut]
        var meta = meta0
        meta["levels"] = r.levels.map { ["level": $0.level, "expanded": $0.expanded, "start_states": $0.startStates, "max_stage": $0.maxStage, "found": $0.found, "timed_out": $0.timedOut, "heuristic": $0.heuristic, "heuristic_edges": $0.heuristicEdges, "ms": ($0.ms).rounded(), "stuck_lat": $0.stuckLat, "stuck_lon": $0.stuckLon, "stuck_road_m": $0.stuckRoad_m.rounded(), "skipped": $0.skipped, "walk_ms": ($0.walkMs).rounded(), "reach_edges": $0.reachEdges, "stuck_edge_len_m": $0.stuckEdgeLen_m.rounded(), "stuck_edge_dmax_m": $0.stuckEdgeDMax_m.rounded()] as [String: Any] }
        let outDoc: [String: Any] = ["schema": "lowbridge.snapped-route.v1", "name": name, "points": r.points.map { [(($0[0] * 1e6).rounded() / 1e6), (($0[1] * 1e6).rounded() / 1e6)] }, "meta": meta]
        try! JSONSerialization.data(withJSONObject: outDoc, options: [.sortedKeys]).write(to: URL(fileURLWithPath: a[3] + "/" + name + ".route.json"))
        var line = meta; line["name"] = name
        print(String(data: try! JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]), encoding: .utf8)!)
    }
case "preempt":
    engine.prepare()
    var req = RouteRequest(origin: Coordinate(lat: 35.5951, lon: -82.5515), destination: Coordinate(lat: 34.2257, lon: -77.9447))  // Asheville to Wilmington
    req.options = RouteOptions(); req.options?.alternatives = 3
    let cancelling = a.contains("--cancel"), runs = a.firstIndex(of: "--runs").flatMap { Int(a[$0 + 1]) } ?? 5
    let queue = DispatchQueue(label: "preempt", qos: .userInitiated)  // the app's serial engine queue
    var plain = req; plain.options = nil
    print("alternatives request alone: \(String(format: "%.0f", { let t = now(); _ = engine.route(req); return Double(now() - t) / 1e6 }())) ms")
    print("mode,offset_ms,reroute_wait_ms,alternatives_ended_ms")
    for offset in [100, 250, 400, 600, 800] {
        for _ in 0..<runs {
            let token = CancelToken(), done = DispatchSemaphore(value: 0), started = DispatchSemaphore(value: 0)
            var altEnded = 0.0, wait = 0.0
            let t0 = now()
            queue.async { _ = engine.route(req, cancel: token); altEnded = Double(now() - t0) / 1e6; done.signal() }
            Thread.sleep(forTimeInterval: Double(offset) / 1000)
            let ask = now()  // the reroute is requested
            if cancelling { token.cancel() }
            queue.async { wait = Double(now() - ask) / 1e6; started.signal() }
            started.wait(); done.wait()
            print("\(cancelling ? "cancel" : "wait"),\(offset),\(String(format: "%.2f", wait)),\(String(format: "%.0f", altEnded))")
        }
    }
case "compare":
    // Speed-limit vs learned route per pair: does the route change, and by how much does the ETA move.
    guard let model = engine.model else { print("compare needs a valid --speeds file"); exit(2) }
    let dep = a.firstIndex(of: "--depart").flatMap { ISO8601DateFormatter().date(from: a[$0 + 1]) }
    let learned = model.costs(departure: dep)
    let base = SearchOptions(); var lrn = SearchOptions(); lrn.costs = learned
    let g = engine.graph, router = Router(graph: g)
    let rows = try! String(contentsOfFile: a[3], encoding: .utf8).split(separator: "\n").dropFirst().map { $0.split(separator: ",").map(String.init) }
    var out = "idx,s,t,band,changed,base_eta_s,learned_eta_s,base_route_learned_eta_s,base_km,learned_km,shared_frac\n"
    for r in rows {
        let (s, t) = (Int(r[1])!, Int(r[2])!)
        guard let b = router.route(from: s, to: t, base), let l = router.route(from: s, to: t, lrn) else { continue }
        func km(_ e: [Int]) -> Double { e.reduce(0) { $0 + g.lengthM($1) } / 1000 }
        let onLearned = Double(b.edges.reduce(0) { $0 + Int(learned.wt[$1]) }) / 1000 + learned.tripConstantS
        let inB = Set(b.edges), shared = l.edges.filter(inB.contains).reduce(0.0) { $0 + g.lengthM($1) } / 1000
        out += "\(r[0]),\(s),\(t),\(learned.band),\(b.edges == l.edges ? 0 : 1),\(Double(b.costMs) / 1000),\(Double(l.costMs) / 1000 + learned.tripConstantS),\(onLearned),\(km(b.edges)),\(km(l.edges)),\(shared / max(km(l.edges), 1e-9))\n"
    }
    try! out.write(toFile: a[4], atomically: true, encoding: .utf8)
default:
    print("unknown command \(a[1])"); exit(2)
}
