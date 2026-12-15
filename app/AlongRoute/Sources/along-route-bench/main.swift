// Usage: along-route-bench GRAPH SEARCH.sqlite [repeats]
// Times stopsAlongRoute on Triangle routes (release build, this Mac, not the phone). Prints a markdown table.
import Foundation
import LowbridgeAlongRoute
import LowbridgeEngine
import LowbridgeSearch

let a = CommandLine.arguments
guard a.count >= 3 else { print("usage: along-route-bench GRAPH SEARCH.sqlite [repeats]"); exit(2) }
let repeats = a.count > 3 ? Int(a[3]) ?? 20 : 20
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
let t0 = now()
let engine = try Engine(graphPath: a[1])
let t1 = now(); engine.prepare()
let index = try SearchIndex(path: a[2])
print("load graph \(Double(t1 - t0) / 1e6) ms, snap index \(Double(now() - t1) / 1e6) ms")
let finder = AlongRoute(engine: engine, index: index)

typealias C = LowbridgeEngine.Coordinate
let trips: [(String, C, C)] = [
    ("Durham to Raleigh", C(lat: 35.9940, lon: -78.8986), C(lat: 35.7796, lon: -78.6382)),
    ("Chapel Hill to Raleigh", C(lat: 35.9132, lon: -79.0558), C(lat: 35.8436, lon: -78.7120)),
    ("Durham to Burlington", C(lat: 35.9940, lon: -78.8986), C(lat: 36.0957, lon: -79.4378)),
    ("Cary to Durham", C(lat: 35.7915, lon: -78.7811), C(lat: 36.0014, lon: -78.9382)),
]
let queries: [(String, StopQuery)] = [("coffee", .category("coffee")), ("fuel", .category("fuel")), ("restaurant", .category("restaurant")),
                                      ("starbucks", .text("starbucks")), ("pharmacy", .category("pharmacy"))]
func pct(_ v: [Double], _ p: Double) -> Double { v.sorted()[min(v.count - 1, Int(p * Double(v.count)))] }
print("| trip | km | query | candidates | reachable | top result (+min) | median ms | p95 ms | max ms | of which search / detours (median ms) |\n|---|---|---|---|---|---|---|---|---|---|")
for (name, o, d) in trips {
    guard let r = engine.route(RouteRequest(origin: o, destination: d)).route else { print("| \(name) | no route |"); continue }
    for (qn, q) in queries {
        var total: [Double] = [], cand: [Double] = [], det: [Double] = [], last: AlongRouteResult?
        for i in 0...repeats {
            let res = try finder.stopsAlongRoute(route: r, query: q, n: 5, maxDetourMin: 10)
            if i > 0 { total.append(res.timing.totalMs); cand.append(res.timing.candidatesMs); det.append(res.timing.detoursMs) }
            last = res
        }
        let top = last!.stops.first.map { "\($0.name) +\($0.detour_min)" } ?? "none"
        print(String(format: "| %@ | %.1f | %@ | %d | %d | %@ | %.0f | %.0f | %.0f | %.0f / %.0f |", name, r.distance_m / 1000, qn, last!.candidates, last!.reachable, top,
                     pct(total, 0.5), pct(total, 0.95), total.max()!, pct(cand, 0.5), pct(det, 0.5)))
    }
}
