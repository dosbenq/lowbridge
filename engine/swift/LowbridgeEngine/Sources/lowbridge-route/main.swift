// lowbridge-route: answer a route.md request, or benchmark node-to-node / full routes.
//   lowbridge-route route <graph> <request.json|->
//   lowbridge-route bench <graph> <pairs.csv> <out.csv> [--no-restrictions] [--full]
//   lowbridge-route info <graph> [--crc]
// pairs.csv columns: idx,s,t,s_lat,s_lon,t_lat,t_lon (scripts/m1/lb-011/pairs.py).
import Foundation
import LowbridgeEngine

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
let a = CommandLine.arguments
guard a.count >= 3 else { print("usage: lowbridge-route route|bench|info <graph> ..."); exit(2) }
let t0 = now()
let engine: Engine
do { engine = try Engine(graphPath: a[2]) } catch { print("load failed: \(error)"); exit(1) }
let loadMs = Double(now() - t0) / 1e6

switch a[1] {
case "info":
    let g = engine.graph, s = g.restrictionStats
    print("nodes=\(g.nodeCount) edges=\(g.edgeCount) load_ms=\(String(format: "%.1f", loadMs))")
    print("turn_restrictions=\(s.total) via_way=\(s.viaWay) hgv_only=\(s.hgvOnly) conditional=\(s.conditional)")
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
    var o = SearchOptions(); o.turnRestrictions = !a.contains("--no-restrictions")
    let rows = try! String(contentsOfFile: a[3], encoding: .utf8).split(separator: "\n").dropFirst()
        .map { $0.split(separator: ",").map(String.init) }
    if full { engine.prepare() }
    let router = Router(graph: engine.graph)
    var out = full ? "idx,s,t,status,duration_ms,distance_m,maneuvers,compute_ns\n" : "idx,s,t,dist_ms,settled,edges,query_ns\n"
    var times: [Double] = []
    for r in rows {
        let (s, t) = (Int(r[1])!, Int(r[2])!)
        let q0 = now()
        if full {
            let req = RouteRequest(origin: Coordinate(lat: Double(r[3])!, lon: Double(r[4])!),
                                   destination: Coordinate(lat: Double(r[5])!, lon: Double(r[6])!))
            let resp = engine.route(req)
            let dt = now() - q0
            let rt = resp.route
            out += "\(r[0]),\(s),\(t),\(resp.error?.code ?? "ok"),\(rt.map { Int(($0.duration_s * 1000).rounded()) } ?? -1),\(rt?.distance_m ?? -1),\(rt?.maneuvers.count ?? 0),\(dt)\n"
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
default:
    print("unknown command \(a[1])"); exit(2)
}
