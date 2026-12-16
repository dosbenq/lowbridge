// lowbridge-traffic: the app's live-traffic path (LB-199) without the network, for the Mac measurement harness.
//   lowbridge-traffic serve <graph> [--speeds <file>]
// One JSON command per stdin line, one JSON answer per stdout line:
//   {"cmd": "corridor", "request": {route.md request}, "horizon_s": 2400}
//      -> {"tiles": [[z, x, y], ...], "response": {route.md response at typical speeds}}
//   {"cmd": "route", "request": {...}, "tiles": [{"z": 12, "x": .., "y": .., "mvt_b64": ".."}], "age_s": 30}
//      -> {"response": {route.md response with the overlay}, "stats": {tiles, pieces, matched, edges, closed, ...}}
// Tiles arrive as decoded (not gzipped) MVT bytes and live only for that command: nothing is written to disk or logged. The
// overlay is built by the same Engine.trafficOverlay the app calls.
import Foundation
import LowbridgeEngine

let a = CommandLine.arguments
guard a.count >= 3, a[1] == "serve" else { print("usage: lowbridge-traffic serve <graph> [--speeds <file>]"); exit(2) }
let engine: Engine
do { engine = try Engine(graphPath: a[2], speedsPath: a.firstIndex(of: "--speeds").map { a[$0 + 1] }) } catch { print("load failed: \(error)"); exit(1) }
engine.prepare()

struct TileIn: Decodable { var z: Int, x: Int, y: Int, mvt_b64: String }
struct Command: Decodable { var cmd: String; var request: RouteRequest; var horizon_s: Double?; var tiles: [TileIn]?; var age_s: Double? }
struct CorridorOut: Encodable { var tiles: [[Int]]; var response: RouteResponse }
struct RouteOut: Encodable { var response: RouteResponse; var stats: TrafficMatchStats?; var match_rate: Double?; var overlay_ms: Double? }
struct Failure: Encodable { var error: String }

let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
func emit<T: Encodable>(_ v: T) { var d = (try? enc.encode(v)) ?? Data("{\"error\":\"encode\"}".utf8); d.append(10); FileHandle.standardOutput.write(d) }

while let line = readLine() {
    guard let c = try? JSONDecoder().decode(Command.self, from: Data(line.utf8)) else { emit(Failure(error: "bad command")); continue }
    switch c.cmd {
    case "corridor":
        let resp = engine.route(c.request)
        let tiles = resp.route.map { Engine.corridorTiles(route: $0, horizon_s: c.horizon_s ?? 2400) } ?? []
        emit(CorridorOut(tiles: tiles.map { [$0.z, $0.x, $0.y] }, response: resp))
    case "route":
        var req = c.request
        var stats: TrafficMatchStats?, ms: Double?
        if let ts = c.tiles {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let data = ts.compactMap { t in Data(base64Encoded: t.mvt_b64).map { (TileID(z: t.z, x: t.x, y: t.y), $0) } }
            let (o, s) = engine.trafficOverlay(tiles: data, age_s: c.age_s ?? 0)
            ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            req.traffic = o; stats = s
        }
        emit(RouteOut(response: engine.route(req), stats: stats, match_rate: stats?.matchRate, overlay_ms: ms))
    default:
        emit(Failure(error: "unknown cmd"))
    }
}
