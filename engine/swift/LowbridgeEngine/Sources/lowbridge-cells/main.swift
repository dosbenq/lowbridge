// lowbridge-cells: route from fetched graph cells, and the WW-7 gate (cells against the whole graph on the 500 route-quality trips).
//   lowbridge-cells route <cells dir> <request.json|-> [--config auto,end4,buf3] [--list-cells file]
//   lowbridge-cells compare <cells dir> <trips.json> <out.csv> --config a --against b
//   lowbridge-cells gate <whole.graph> <cells dir> <trips500.json> <out dir> [--config auto,end4,buf3] [--limit n] [--slice i/n] [--warm]
// The gate routes every trip twice with the engine's real costs (turn and intersection costs, restrictions, the 50 truck trips with
// vehicle limits, a fixed departure time): on the whole graph and through the cells, then compares the edge sequences and times.
import Foundation
import LowbridgeEngine

let a = CommandLine.arguments
#if !canImport(Darwin)
@inline(__always) func autoreleasepool<T>(_ body: () throws -> T) rethrows -> T { try body() }  // Linux has no autorelease pools
#endif
func opt(_ k: String) -> String? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
guard a.count >= 4 else { print("usage: lowbridge-cells route|gate ..."); exit(2) }
let config = CorridorConfig(parsing: opt("--config") ?? "auto,end4,buf3")
let DEPART = "2026-12-16T10:00:00-05:00"  // as scripts/rq/compare.py

func peakRSSMB() -> Double {
    #if canImport(Darwin)
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_maxrss) / 1_048_576  // bytes on macOS
    #else
    return 0  // not measured off Apple platforms
    #endif
}
/// The memory the system counts against the process: now, and the most so far.
func footprintMB() -> (now: Double, peak: Double) {
    #if canImport(Darwin)
    var i = task_vm_info_data_t()
    var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return (Double(i.phys_footprint) / 1_048_576, Double(i.ledger_phys_footprint_peak) / 1_048_576)
    #else
    return (0, 0)
    #endif
}
/// A trip of a list: `origin`, `destination`, `mode`, and where given `stops` (points) and `avoid` ("tolls", "highways", "ferries").
func tripRequest(_ t: [String: Any], truck: Vehicle?) -> RouteRequest {
    func point(_ p: Any?) -> Coordinate { let c = p as! [String: Double]; return Coordinate(lat: c["lat"]!, lon: c["lon"]!) }
    var req = RouteRequest(origin: point(t["origin"]), destination: point(t["destination"]))
    req.departure_time = DEPART; req.options = RouteOptions(cost_model: "base")
    let avoid = t["avoid"] as? [String] ?? []
    if avoid.contains("tolls") { req.options!.avoid_tolls = true }
    if avoid.contains("highways") { req.options!.avoid_highways = true }
    if avoid.contains("ferries") { req.options!.avoid_ferries = true }
    if let s = t["stops"] as? [[String: Double]] { req.waypoints = s.map { point($0) } }
    if t["mode"] as? String == "truck" { req.vehicle = truck }
    return req
}
/// `--skeleton file`: the highway skeleton that long trips need (`lowbridge-cells skeleton` writes one).
func skeleton() throws -> CellSkeleton? { try opt("--skeleton").map { try CellSkeleton(data: Data(contentsOf: URL(fileURLWithPath: $0))) } }
func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), as: UTF8.self) }

struct Key: Hashable { var way: UInt64, src: UInt64, tgt: UInt64 }
func keys(_ g: Graph, _ ids: [Int]) -> [Key] {
    ids.map { Key(way: g.wayId($0), src: g.nodeOsmId(g.source($0)) ?? 0, tgt: g.nodeOsmId(g.target($0)) ?? 0) }
}

switch a[1] {
case "route":
    let store = try CellStore(root: URL(fileURLWithPath: a[2]))
    let data = a[3] != "-" ? FileManager.default.contents(atPath: a[3])! : FileHandle.standardInput.readDataToEndOfFile()
    let req = try JSONDecoder().decode(RouteRequest.self, from: data)
    if a.contains("--lowmem") { store.scratchDirectory = FileManager.default.temporaryDirectory }
    let r = CellRouter(store: store, config: config)
    r.skeleton = try skeleton()
    let (resp, st) = try r.route(req)
    let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
    FileHandle.standardOutput.write(try enc.encode(resp)); print("")
    if let f = opt("--list-cells") { try st.loaded.sorted().joined(separator: "\n").write(toFile: f, atomically: true, encoding: .utf8) }
    FileHandle.standardError.write(Data("cells: \(st.localCells) local + \(st.hwCells) \(st.hwLevel), \(st.iterations) iterations, fetched \(Double(st.fetchedBytes) / 1e6) MB, read \(st.fetchSeconds) s, decode \(st.decodeSeconds) s, join \(st.joinSeconds) s, route \(st.routeSeconds) s, total \(st.totalSeconds) s\n".utf8))
case "skeleton":
    // lowbridge-cells skeleton <cells dir> <out>: the highway skeleton of a set (CellSkeleton.swift); compress it with xz to ship it
    let sk = try CellSkeleton(cells: try CellStore(root: URL(fileURLWithPath: a[2])))
    let d = sk.encoded()
    try d.write(to: URL(fileURLWithPath: a[3]))
    print("\(sk.nodeCount) nodes, \(sk.edgeCount) edges, \(d.count) bytes, reads back: \(try CellSkeleton(data: d).edgeCount == sk.edgeCount)")
case "towns":
    // lowbridge-cells towns <skeleton file> <whole graph> [--inside lon0,lat0,lon1,lat1]: the skeleton's town squares against the engine's own answer on a graph that
    // has every road. "only in the table" has to be 0: such a road would be charged too much by the bound. --inside: away from the cut of a graph of one area.
    guard let towns = try CellSkeleton(data: Data(contentsOf: URL(fileURLWithPath: a[2]))).towns else { print("no town squares in this file"); exit(1) }
    print(try towns.check(graph: a[3], inside: opt("--inside").map { $0.split(separator: ",").map { Double($0)! } }))
case "bound":
    // lowbridge-cells bound <us48.graph> <trips.json> <answers dir> [--only id,id]: next to each <id>.json, the cells a route at least that fast can use
    // (<id>.tiles, Bound.swift). `trips <cells dir> ... --all-roads <answers dir>` then routes on every road of those cells.
    let g = try MappedGraph(path: a[2]), junctions = g.junctions()
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[3])!) as! [String: Any]
    let only = opt("--only").map { Set($0.split(separator: ",").map(String.init)) }
    for t in tj["trips"] as! [[String: Any]] {
        let id = t["id"] as! String, out = a[4] + "/\(id).tiles"
        if let o = only, !o.contains(id) { continue }
        guard !FileManager.default.fileExists(atPath: out), let d = FileManager.default.contents(atPath: a[4] + "/\(id).json"),
              let route = try JSONDecoder().decode(RouteResponse.self, from: d).route else { continue }
        let secs = route.duration_s
        let req = tripRequest(t, truck: nil), t0 = Date(), stops = [req.origin] + (req.waypoints ?? []) + [req.destination]
        let stat = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[4] + "/\(id).stats.json")!) as! [String: Any]
        // a trip with stops is bounded leg by leg; with what the search charged each beyond the clock
        let price = stat["search_price_s"] as? [Double] ?? [], legs = route.legs?.map(\.duration_s) ?? [secs]
        var r = (tiles: Set<CellTile>(), least: 0.0, edges: 0)
        for (i, ab) in zip(stops, stops.dropFirst()).enumerated() {
            let x = tilesOfRoutes(g, ab.0, ab.1, within: (legs[i] + (i < price.count ? price[i] : 0) + 1) * 1000, avoid: req.options, floor: SearchFloor(IntersectionParams(), req), junctions: junctions)
            r.tiles.formUnion(x.tiles); r.least += x.least; r.edges += x.edges
        }
        try r.tiles.sorted().map { "\($0.x)/\($0.y)" }.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        print("\(id): \(secs) s from cells, at least \(r.least) s; \(r.edges) roads can be on a route as fast, in \(r.tiles.count) tiles; \(Int(Date().timeIntervalSince(t0))) s, \(Int(footprintMB().peak)) MB"); fflush(stdout)
    }
case "trips":
    // lowbridge-cells trips <whole.graph | cells dir> <trips.json> <out dir> [--only id,id] [--config c --skeleton f --lowmem]: each trip's response as
    // <id>.json, from a whole graph (the reference) or from cells. scripts/ww/long_trips.py compares two such folders.
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[3])!) as! [String: Any]
    let truck = try JSONDecoder().decode(Vehicle.self, from: JSONSerialization.data(withJSONObject: tj["truck_profile"]!))
    let only = opt("--only").map { Set($0.split(separator: ",").map(String.init)) }
    try FileManager.default.createDirectory(atPath: a[4], withIntermediateDirectories: true)
    var whole: Engine?, router: CellRouter?
    if a[2].hasSuffix(".graph") { whole = try Engine(graphPath: a[2]) } else {
        let store = try CellStore(root: URL(fileURLWithPath: a[2]))
        if a.contains("--lowmem") { store.scratchDirectory = FileManager.default.temporaryDirectory }
        router = CellRouter(store: store, config: config)
        router!.skeleton = try skeleton()
        if a.contains("--trace") { let t0 = Date(); router!.trace = { FileHandle.standardError.write(Data((String(format: "%6.1f s %5.1f s cpu %5.0f MB now %5.0f MB peak  ", Date().timeIntervalSince(t0), Double(clock()) / Double(CLOCKS_PER_SEC), footprintMB().now, footprintMB().peak) + $0 + "\n").utf8)) } }
    }
    let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
    for t in tj["trips"] as! [[String: Any]] {
        let id = t["id"] as! String
        if let o = only, !o.contains(id) { continue }
        let req = tripRequest(t, truck: truck), t0 = Date(), c0 = clock()
        var st = CellRouteStats(), resp: RouteResponse, price: [Double] = []
        if let dir = opt("--all-roads"), let r = router {
            let tiles = try String(contentsOfFile: dir + "/\(id).tiles", encoding: .utf8).split(separator: "\n").map { l -> (level: String, tile: CellTile) in
                let p = l.split(separator: "/"); return ("local", CellTile(Int(p[0])!, Int(p[1])!))
            }
            let (g, js) = try CellJoin.join(try r.store.cells(tiles), scratch: r.store.scratchDirectory)
            let whole = Engine(graph: g)
            resp = whole.route(req)
            price = resp.route.map { whole.searchPrice($0, req) } ?? []
            st.localCells = js.cells; st.nodes = js.nodes; st.edges = js.edges; st.unresolvedRestrictions = js.unresolvedRestrictions
            r.store.clearCache()
        } else if let w = whole { resp = w.route(req) } else {
            (resp, st) = try router!.route(req)
            price = resp.route.flatMap { r in router!.lastEngine?.searchPrice(r, req) } ?? []
        }
        try enc.encode(resp).write(to: URL(fileURLWithPath: a[4] + "/\(id).json"))
        let row: [String: Any] = ["id": id, "status": resp.error?.code ?? "ok", "wall_s": Date().timeIntervalSince(t0), "cpu_s": Double(clock() - c0) / Double(CLOCKS_PER_SEC), "peak_mb": footprintMB().peak,
                                  "local_cells": st.localCells, "hw_cells": st.hwCells, "rounds": st.iterations, "nodes": st.nodes, "edges": st.edges, "fetched_mb": Double(st.fetchedBytes) / 1e6,
                                  "read_s": st.fetchSeconds, "decode_s": st.decodeSeconds, "join_s": st.joinSeconds, "route_s": st.routeSeconds, "unresolved": st.unresolvedRestrictions, "search_price_s": price]
        try json(row).write(toFile: a[4] + "/\(id).stats.json", atomically: true, encoding: .utf8)
        print(json(row)); fflush(stdout)
    }
case "longalts":
    // lowbridge-cells longalts <cells dir> <trips.json> <out.json> --skeleton f --config c [--only id,id]: alternatives of long trips as the app asks for them
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[3])!) as! [String: Any], only = opt("--only").map { Set($0.split(separator: ",").map(String.init)) }
    let truck = try JSONDecoder().decode(Vehicle.self, from: JSONSerialization.data(withJSONObject: tj["truck_profile"]!))
    var out: [[String: Any]] = []
    for t in tj["trips"] as! [[String: Any]] where only?.contains(t["id"] as! String) != false {
        try autoreleasepool {
            let store = try CellStore(root: URL(fileURLWithPath: a[2])); store.scratchDirectory = FileManager.default.temporaryDirectory
            let r = CellRouter(store: store, config: config); r.skeleton = try skeleton(); r.maxTripKm = 400
            if a.contains("--trace") { r.trace = { print("  \(Int(footprintMB().now)) MB now, \(Int(footprintMB().peak)) MB peak: \($0)") } }
            var req = tripRequest(t, truck: truck)
            guard let best = try r.route(req).response.route else { return }
            let before = footprintMB(), t0 = Date()
            req.options!.alternatives = 3
            var row: [String: Any] = ["id": t["id"]!, "best_s": best.duration_s, "plan_peak_mb": before.peak]
            if let w = try r.routeWithAlternatives(req) {
                let rs = w.response.routes ?? [w.response.route!]
                row["alts"] = rs.count - 1; row["extra_min"] = rs.dropFirst().map { ($0.duration_s - rs[0].duration_s) / 60 }; row["wide_best_s"] = rs[0].duration_s; row["same_best"] = rs[0].geometry.coordinates == best.geometry.coordinates
                row["edges"] = w.stats.edges; row["mb"] = Double(w.stats.fetchedBytes) / 1e6; row["s"] = Date().timeIntervalSince(t0)
            }
            row["peak_mb"] = footprintMB().peak
            out.append(row); print(json(row)); fflush(stdout)
        }
    }
    try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: a[4]))
case "stretch":
    // lowbridge-cells stretch <cells dir> <trips.json> <answers dir> <out.json> --skeleton f --config c: the first stretch of each trip (CellFirstStretch.swift)
    // against the start of its whole route (<answers dir>/<id>.json): MB read, time, how much of the stretch lies on the whole route, and else the seconds it costs.
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[3])!) as! [String: Any]
    let truck = try JSONDecoder().decode(Vehicle.self, from: JSONSerialization.data(withJSONObject: tj["truck_profile"]!))
    var rows: [[String: Any]] = []
    for t in tj["trips"] as! [[String: Any]] {
        try autoreleasepool {
            let id = t["id"] as! String, store = try CellStore(root: URL(fileURLWithPath: a[2]))
            store.scratchDirectory = FileManager.default.temporaryDirectory
            let r = CellRouter(store: store, config: config); r.skeleton = try skeleton()
            r.trace = { print("  \(id): \($0)") }
            guard let full = FileManager.default.contents(atPath: a[4] + "/\(id).json").flatMap({ try? JSONDecoder().decode(RouteResponse.self, from: $0).route }) else { return }
            let t0 = Date()
            var row: [String: Any] = ["id": id, "full_s": full.duration_s]
            if let f = try r.firstStretch(tripRequest(t, truck: truck)), let s = f.response.route {
                let wall = Date().timeIntervalSince(t0)
                // same line from the start: the first point of the stretch that is not on the whole route
                let on = Set(full.geometry.coordinates.map { "\($0[0]) \($0[1])" }), pts = s.geometry.coordinates
                var same = 0.0, all = 0.0, still = true
                for (p, q) in zip(pts, pts.dropFirst()) {
                    let d = hypot((q[1] - p[1]) * 110.574, (q[0] - p[0]) * 111.32 * cos(p[1] * .pi / 180))
                    all += d
                    if still && on.contains("\(q[0]) \(q[1])") { same += d } else if q != pts.last { still = false }
                }
                row["km"] = s.distance_m / 1000; row["same_km"] = same; row["line_km"] = all; row["mb"] = Double(f.stats.fetchedBytes) / 1e6; row["cells"] = f.stats.localCells; row["wall_s"] = wall
                row["rounds"] = f.stats.iterations; row["estimate_s"] = s.duration_s + f.restSeconds; row["peak_mb"] = footprintMB().peak; row["warnings"] = s.warnings.map(\.code)
                if same < all - 1.5 {  // another way than the whole route: what it costs to have set off on it
                    var onward = tripRequest(t, truck: truck); onward.origin = Coordinate(lat: pts[pts.count - 1][1], lon: pts[pts.count - 1][0])
                    if let rest = try r.route(onward).response.route { row["cost_s"] = s.duration_s + rest.duration_s - full.duration_s }
                }
            }
            rows.append(row); print(json(row)); fflush(stdout)
        }
    }
    try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: a[5]))
case "graphs":
    // lowbridge-cells graphs <a.graph> <b.graph> <trips.json>: the same trips on two whole graphs, for checking a reference (results/nav/NAV-1.md)
    let x = try Engine(graphPath: a[2]), y = try Engine(graphPath: a[3])
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[4])!) as! [String: Any]
    let truck = try JSONDecoder().decode(Vehicle.self, from: JSONSerialization.data(withJSONObject: tj["truck_profile"]!))
    var same = 0, n = 0
    for t in tj["trips"] as! [[String: Any]] {
        let o = t["origin"] as! [String: Double], d = t["destination"] as! [String: Double]
        var req = RouteRequest(origin: Coordinate(lat: o["lat"]!, lon: o["lon"]!), destination: Coordinate(lat: d["lat"]!, lon: d["lon"]!))
        req.departure_time = DEPART; req.options = RouteOptions(cost_model: "base")
        if t["mode"] as? String == "truck" { req.vehicle = truck }
        let p = x.route(req), q = y.route(req)
        func say(_ r: RouteResponse) -> [String] { r.route.map { r in r.maneuvers.map { "\($0.instruction) \($0.distance_m) \($0.lane_guidance?.lanes.count ?? -1)" } + r.warnings.map(\.message) + ["\(r.duration_s) \(r.distance_m)"] } ?? [r.error?.code ?? ""] }
        n += 1
        if say(p) == say(q) && p.route?.geometry.coordinates == q.route?.geometry.coordinates && keys(x.graph, p.route?.edge_ids ?? []) == keys(y.graph, q.route?.edge_ids ?? []) { same += 1 }
        else { print("\(t["id"] ?? n): \(p.route?.duration_s ?? -1) and \(q.route?.duration_s ?? -1)") }
    }
    print("\(same) of \(n) trips the same (edges, time, geometry, instructions, lanes, warnings)")
case "gate":
    guard a.count >= 6 else { print("usage: lowbridge-cells gate <whole.graph> <cells dir> <trips.json> <out dir> ..."); exit(2) }
    let whole = try Engine(graphPath: a[2])
    whole.prepare()
    let store = try CellStore(root: URL(fileURLWithPath: a[3]))
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[4])!) as! [String: Any]
    var trips = tj["trips"] as! [[String: Any]]
    let truck = try JSONDecoder().decode(Vehicle.self, from: JSONSerialization.data(withJSONObject: tj["truck_profile"]!))
    if let l = opt("--limit").flatMap({ Int($0) }) { trips = Array(trips.prefix(l)) }
    if let s = opt("--slice") { let p = s.split(separator: "/").map { Int($0)! }; trips = trips.enumerated().filter { $0.offset % p[1] == p[0] }.map { $0.element } }
    // --reroute: each trip is routed, then rerouted from beside it on the loaded roads, and the reroute is what is compared.
    let warm = a.contains("--warm")
    if a.contains("--lowmem") { store.scratchDirectory = FileManager.default.temporaryDirectory }
    let out = a[5]
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    let router = CellRouter(store: store, config: config)
    router.skeleton = try skeleton()
    let zl = store.index.levels["local"]!.zoom
    var rows: [[String: Any]] = [], counts: [String: Int] = [:]
    var csv = "id,stratum,mode,class,whole_s,cells_s,whole_km,cells_km,local_cells,hw_cells,hw_level,iterations,fetched_mb,files,fetch_s,decode_s,join_s,route_s,total_s,nodes,edges,unknown_restr,unresolved_restr,note\n"
    var mbs: [Double] = []
    for (i, t) in trips.enumerated() {
        let o = t["origin"] as! [String: Double], d = t["destination"] as! [String: Double]
        var req = RouteRequest(origin: Coordinate(lat: o["lat"]!, lon: o["lon"]!), destination: Coordinate(lat: d["lat"]!, lon: d["lon"]!))
        req.departure_time = DEPART; req.options = RouteOptions(cost_model: "base")
        let mode = t["mode"] as? String ?? "car"
        if mode == "truck" { req.vehicle = truck }
        if !warm { store.clearCache() }
        var cls = "", note = "", st = CellRouteStats(), cr: RouteResponse? = nil
        do {
            let r = try router.route(req); cr = r.response; st = r.stats
            if a.contains("--reroute"), let c = r.response.route?.geometry.coordinates, c.count > 2 {
                // then a driver who left that route: from 300 m beside the point a third of the way along, on the roads already loaded
                let p = c[c.count / 3]
                req.origin = Coordinate(lat: p[1] + 0.0027, lon: p[0])
                if let rr = try router.reroute(req) { cr = rr.response; st = rr.stats } else {
                    counts["reroute needs cells", default: 0] += 1
                    let full = try router.route(req); cr = full.response; st = full.stats
                }
            }
        } catch { cls = "error"; note = "\(error)" }
        let w = whole.route(req)
        var wd = -1.0, cd = -1.0, wk = -1.0, ck = -1.0
        if let wr = w.route { wd = wr.duration_s; wk = wr.distance_m / 1000 }
        if let cro = cr?.route { cd = cro.duration_s; ck = cro.distance_m / 1000 }
        if cls == "" {
            if w.status != "ok" || cr?.status != "ok" {
                cls = (w.status == cr?.status ?? "") && w.error?.code == cr?.error?.code ? "same error (\(w.error?.code ?? ""))" : "status differs"
                note = "whole: \(w.error?.code ?? w.status), cells: \(cr?.error?.code ?? cr?.status ?? "none")"
            } else {
                let kw = keys(whole.graph, w.route!.edge_ids ?? []), kc = keys(router.lastGraph!, cr!.route!.edge_ids ?? [])
                if kw == kc {
                    cls = abs(wd - cd) < 1e-6 ? "same" : "same edges, different time"; if cls != "same" { note = "\(wd) vs \(cd)" }
                    // the same edges must also give the same drive: distance, geometry, every maneuver (type, text, lanes) and warning
                    let a = w.route!, b = cr!.route!
                    func guide(_ r: Route) -> [String] { r.maneuvers.map { "\($0.type)/\($0.modifier ?? "") \($0.instruction) \($0.distance_m) \($0.lane_guidance?.lanes.count ?? -1)" } + r.warnings.map(\.code) }
                    if cls == "same" && (abs(a.distance_m - b.distance_m) > 1e-6 || a.geometry.coordinates != b.geometry.coordinates || guide(a) != guide(b)) {
                        cls = "same edges, different guidance"; note = "maneuvers \(a.maneuvers.count) vs \(b.maneuvers.count)"
                    }
                }
                else if abs(wd - cd) < 1e-3 { cls = "tie (other edges, same time)" }
                else if cd < wd { cls = "cells faster than whole" }
                else {
                    // why: is every road of the whole-graph route in the joined graph?
                    let g = router.lastGraph!
                    var idx = [UInt64: Int](); idx.reserveCapacity(g.nodeCount)
                    for n in 0..<g.nodeCount { if let k = g.nodeOsmId(n) { idx[k] = n } }
                    var missing = Set<String>()
                    for e in w.route!.edge_ids ?? [] {
                        let s = whole.graph.nodeOsmId(whole.graph.source(e))!, tg = whole.graph.nodeOsmId(whole.graph.target(e))!, way = whole.graph.wayId(e)
                        var found = false
                        if let u = idx[s] { found = g.outEdges(u).contains { g.wayId($0) == way && g.nodeOsmId(g.target($0)) == tg } }
                        if !found {
                            let c = whole.graph.coord(node: whole.graph.source(e)), t = cellTile(lat: c.lat, lon: c.lon, zoom: zl)
                            missing.insert("\(t.x)/\(t.y)")
                        }
                    }
                    cls = missing.isEmpty ? "whole route is in the joined graph, other choice" : "whole route uses roads that were not loaded"
                    note = missing.isEmpty ? "\(wd) vs \(cd)" : "cells not loaded: \(missing.sorted().joined(separator: " ")); \(wd) vs \(cd)"
                }
            }
        }
        counts[cls, default: 0] += 1
        mbs.append(Double(st.fetchedBytes) / 1e6)
        let id = t["id"] as? String ?? "\(i)"
        csv += "\(id),\(t["stratum"] as? String ?? ""),\(mode),\(cls),\(wd),\(cd),\(wk),\(ck),\(st.localCells),\(st.hwCells),\(st.hwLevel),\(st.iterations),\(Double(st.fetchedBytes) / 1e6),\(st.fetchedFiles),\(st.fetchSeconds),\(st.decodeSeconds),\(st.joinSeconds),\(st.routeSeconds),\(st.totalSeconds),\(st.nodes),\(st.edges),\(st.unknownRestrictions),\(st.unresolvedRestrictions),\"\(note)\"\n"
        rows.append(["id": id, "class": cls, "note": note])
        if i % 10 == 9 || i == trips.count - 1 {
            print("\(i + 1)/\(trips.count) \(json(counts)) peak_rss_mb=\(Int(peakRSSMB()))"); fflush(stdout)
            try csv.write(toFile: out + "/trips.csv", atomically: true, encoding: .utf8)
        }
    }
    let sorted = mbs.sorted()
    let same = counts["same", default: 0], tie = counts["tie (other edges, same time)", default: 0]
    let summary: [String: Any] = ["config": config.description, "trips": trips.count, "same": same, "tie": tie, "same_pct": 100 * Double(same) / Double(trips.count),
                                  "same_or_tie_pct": 100 * Double(same + tie) / Double(trips.count), "classes": counts,
                                  "fetched_mb": ["median": sorted[sorted.count / 2], "p95": sorted[Int(Double(sorted.count) * 0.95)], "max": sorted.last!],
                                  "peak_rss_mb": peakRSSMB(), "warm": warm]
    try json(summary).write(toFile: out + "/summary.json", atomically: true, encoding: .utf8)
    print(json(summary))
case "calibrate":
    // lowbridge-cells calibrate <cells dir> <trips.json> <out.jsonl> [--params a.json,b.json] [--slice i/n]: route every trip from cells and write, per
    // trip and parameter file, time, km, geometry and the per-edge trace (NAV-3, scripts/nav3). The corridor is the first parameter
    // set's; the others are routed on the same joined graph (good for comparing, not for a final answer: run them alone for that).
    guard a.count >= 5 else { print("usage: lowbridge-cells calibrate <cells dir> <trips.json> <out.jsonl> ..."); exit(2) }
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[3])!) as! [String: Any]
    var trips = tj["trips"] as! [[String: Any]]
    // Trips `x`, `x@am`, `x@pm` are one trip at several times: same slice, and routed on the roads loaded for the first.
    func base(_ t: [String: Any]) -> String { String((t["id"] as! String).split(separator: "@")[0]) }
    if let s = opt("--slice") {
        let p = s.split(separator: "/").map { Int($0)! }
        var order: [String: Int] = [:]
        for t in trips where order[base(t)] == nil { order[base(t)] = order.count }
        trips = trips.filter { order[base($0)]! % p[1] == p[0] }
    }
    var loadedFor = ""
    let sets = try (opt("--params")?.split(separator: ",").map(String.init) ?? [""]).map { p in (p, p.isEmpty ? IntersectionParams() : try IntersectionParams.load(path: p)) }
    let truck = try tj["truck_profile"].map { try JSONDecoder().decode(Vehicle.self, from: JSONSerialization.data(withJSONObject: $0)) }
    let store = try CellStore(root: URL(fileURLWithPath: a[2]))
    let router = CellRouter(store: store, config: config)
    router.intersectionParams = sets[0].1
    FileManager.default.createFile(atPath: a[4], contents: nil)
    let fh = FileHandle(forWritingAtPath: a[4])!
    for (n, t) in trips.enumerated() {
        autoreleasepool {
            let o = t["origin"] as! [String: Double], d = t["destination"] as! [String: Double]
            var req = RouteRequest(origin: Coordinate(lat: o["lat"]!, lon: o["lon"]!), destination: Coordinate(lat: d["lat"]!, lon: d["lon"]!))
            req.departure_time = t["depart"] as? String ?? DEPART; req.options = RouteOptions(cost_model: "base")
            if t["mode"] as? String == "truck" { req.vehicle = truck }
            let again = loadedFor == base(t) && router.lastEngine != nil
            if !again { store.clearCache() }
            loadedFor = base(t)
            for (i, s) in sets.enumerated() {
                var row: [String: Any] = ["id": t["id"]!, "params": s.0]
                do {
                    if i > 0 && router.lastEngine == nil { continue }
                    let resp = try i == 0 && !again ? router.route(req).response : { router.lastEngine!.intersectionParams = s.1; return router.lastEngine!.route(req) }()
                    if let r = resp.route, let eng = router.lastEngine {
                        row["s"] = r.duration_s; row["km"] = r.distance_m / 1000; row["line"] = r.geometry.coordinates; row["trace"] = eng.intersections.trace(r)
                    } else { row["error"] = resp.error?.code ?? "error" }
                } catch { row["error"] = "\(error)" }
                fh.write(Data((json(row) + "\n").utf8))
            }
        }
        if n % 10 == 9 { print("\(n + 1)/\(trips.count)"); fflush(stdout) }
    }
case "batch":
    // lowbridge-cells batch <cells dir> <trips.json> [--config c] [--maxkm n] [--calm]: NAV-7 (--calm: ND-6, ask for the Beginner route). Routes every trip of the file and prints one JSON line each
    // (status, error, distance, time, snapped ends, warnings, maneuver kinds, the route's edges as [way id, source osm id, target osm id,
    // road class, metres, flags], cell stats, seconds, peak RSS), for scripts/nav/us_sanity.py, which runs one trip per process.
    let store = try CellStore(root: URL(fileURLWithPath: a[2]))
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[3])!) as! [String: Any]
    let truck = try JSONDecoder().decode(Vehicle.self, from: JSONSerialization.data(withJSONObject: tj["truck_profile"]!))
    if a.contains("--lowmem") { store.scratchDirectory = FileManager.default.temporaryDirectory }
    for t in tj["trips"] as! [[String: Any]] {
        autoreleasepool {
            let o = t["origin"] as! [String: Double], d = t["destination"] as! [String: Double]
            var req = RouteRequest(origin: Coordinate(lat: o["lat"]!, lon: o["lon"]!), destination: Coordinate(lat: d["lat"]!, lon: d["lon"]!))
            req.departure_time = DEPART; req.options = RouteOptions(cost_model: "base")
            if a.contains("--calm") { req.options?.calm = true }  // ND-6: the Beginner route; the row then carries `tradeoff`
            if t["mode"] as? String == "truck" { req.vehicle = truck }
            var row: [String: Any] = ["id": t["id"] as? String ?? "?", "config": config.description]
            let t0 = Date()
            let r = CellRouter(store: store, config: config)
            r.maxTripKm = opt("--maxkm").flatMap { Double($0) }
            do {
                let (resp, st) = try r.route(req)
                row["status"] = resp.status
                if let e = resp.error {
                    row["error"] = e.code; row["message"] = e.message
                    if let b = e.blocking { row["blocking"] = b.map { ["way": Int($0.osm_way_id), "limit": $0.limit, "value": $0.value, "vehicle": $0.vehicle_value ?? -1] as [String: Any] } }
                }
                if let route = resp.route, let g = r.lastGraph {
                    row["distance_m"] = route.distance_m; row["duration_s"] = route.duration_s
                    if let t = route.tradeoff, let d = try? JSONEncoder().encode(t), let o = try? JSONSerialization.jsonObject(with: d) { row["tradeoff"] = o }
                    row["snap_o"] = [route.snapped_origin.lat, route.snapped_origin.lon]; row["snap_d"] = [route.snapped_destination.lat, route.snapped_destination.lon]
                    row["geometry"] = route.geometry.coordinates
                    row["warnings"] = route.warnings.map { ["code": $0.code, "way": $0.osm_way_id.map { Int($0) } ?? 0, "msg": $0.message] as [String: Any] }
                    row["maneuvers"] = route.maneuvers.map { $0.type }
                    row["features"] = (route.road_features ?? []).filter { $0.value != nil }.map { ["type": $0.type, "value": $0.value!, "way": Int($0.osm_way_id)] as [String: Any] }
                    row["edges"] = (route.edge_ids ?? []).map { e in
                        [Int(g.wayId(e)), Int(g.nodeOsmId(g.source(e)) ?? 0), Int(g.nodeOsmId(g.target(e)) ?? 0), Int(g.roadClass(e)), Int(g.lengthM(e)), Int(g.flags(e))] }
                }
                row["cells"] = ["local": st.localCells, "hw": st.hwCells, "hw_level": st.hwLevel, "iterations": st.iterations, "fetched_mb": Double(st.fetchedBytes) / 1e6,
                                "nodes": st.nodes, "edges": st.edges, "unresolved_restr": st.unresolvedRestrictions]
            } catch {
                row["status"] = "error"
                if let e = error as? RouteError { row["error"] = e.code; row["message"] = e.message } else { row["error"] = "exception"; row["message"] = "\(error)" }
            }
            row["seconds"] = Date().timeIntervalSince(t0); row["peak_rss_mb"] = peakRSSMB()
            print(json(row)); fflush(stdout)
        }
    }
case "compare":
    // lowbridge-cells compare <cells dir> <trips.json> <out.csv> --config a --against b: each trip routed from cells twice, with two
    // corridor rules, for trips no whole graph in memory can answer (the reference is the other rule's route).
    guard a.count >= 5 else { print("usage: lowbridge-cells compare <cells dir> <trips.json> <out.csv> --config a --against b"); exit(2) }
    let other = CorridorConfig(parsing: opt("--against") ?? "auto,end4,pop30")
    let tj = try JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: a[3])!) as! [String: Any]
    let truck = try JSONDecoder().decode(Vehicle.self, from: JSONSerialization.data(withJSONObject: tj["truck_profile"]!))
    var csv = "id,mode,class,km,against_km,s,against_s,hw_cells,against_hw_cells,fetched_mb,against_fetched_mb,iterations,against_iterations\n"
    for t in tj["trips"] as! [[String: Any]] {
        let o = t["origin"] as! [String: Double], d = t["destination"] as! [String: Double]
        var req = RouteRequest(origin: Coordinate(lat: o["lat"]!, lon: o["lon"]!), destination: Coordinate(lat: d["lat"]!, lon: d["lon"]!))
        req.departure_time = DEPART; req.options = RouteOptions(cost_model: "base")
        let mode = t["mode"] as? String ?? "car"
        if mode == "truck" { req.vehicle = truck }
        func run(_ c: CorridorConfig) -> (keys: [Key], km: Double, s: Double, st: CellRouteStats, err: String) {
            autoreleasepool {
                do {
                    let r = CellRouter(store: try CellStore(root: URL(fileURLWithPath: a[2])), config: c)
                    let (resp, st) = try r.route(req)
                    guard let route = resp.route else { return ([], -1, -1, st, resp.error?.code ?? "error") }
                    return (keys(r.lastGraph!, route.edge_ids ?? []), route.distance_m / 1000, route.duration_s, st, "")
                } catch { return ([], -1, -1, CellRouteStats(), "\(error)") }
            }
        }
        let x = run(config), y = run(other)
        let cls = x.err != "" || y.err != "" ? (x.err == y.err ? "same error (\(x.err))" : "error: \(x.err) | \(y.err)")
            : x.keys == y.keys ? (abs(x.s - y.s) < 1e-3 ? "same" : "same edges, different time") : abs(x.s - y.s) < 1e-3 ? "tie" : x.s < y.s ? "faster" : "slower"
        let line = "\(t["id"] as? String ?? "?"),\(mode),\(cls),\(x.km),\(y.km),\(x.s),\(y.s),\(x.st.hwCells),\(y.st.hwCells),\(Double(x.st.fetchedBytes) / 1e6),\(Double(y.st.fetchedBytes) / 1e6),\(x.st.iterations),\(y.st.iterations)"
        print(line); fflush(stdout)
        csv += line + "\n"
        try csv.write(toFile: a[4], atomically: true, encoding: .utf8)
    }
case "nav2":
    try nav2(cells: a[2], out: a[3], trips: Array(a.dropFirst(4)), config: config)
default:
    print("unknown command \(a[1])"); exit(2)
}
