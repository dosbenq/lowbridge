// Usage: along-route-bench GRAPH SEARCH.sqlite [repeats] [--intersections]   (--intersections: route and detours with options.intersection_costs)
// Times stopsAlongRoute on Triangle routes (release build, this Mac, not the phone). Prints a markdown table.
import Foundation
import LowbridgeAlongRoute
import LowbridgeEngine
import LowbridgeSearch

let ic = CommandLine.arguments.contains("--intersections")
let a = CommandLine.arguments.filter { $0 != "--intersections" }
guard a.count >= 3 else { print("usage: along-route-bench GRAPH SEARCH.sqlite [repeats]"); exit(2) }
let repeats = a.count > 3 ? Int(a[3]) ?? 20 : 20
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func cpuMs() -> Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e6 }  // CPU time: stable when the Mac is busy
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
print("| trip | km | query | candidates (before / now) | reachable | top result (+min) | median ms (before / now) | p95 ms now | max ms now | search / detours now (median ms) | top 5 changed |\n|---|---|---|---|---|---|---|---|---|---|---|")
for (name, o, d) in trips {
    var req = RouteRequest(origin: o, destination: d)
    if ic { req.options = RouteOptions(intersection_costs: true) }
    guard let r = engine.route(req).route else { print("| \(name) | no route |"); continue }
    for (qn, q) in queries {
        var results: [Bool: [AlongRouteResult]] = [:], total: [Bool: [Double]] = [:], cand: [Double] = [], det: [Double] = []
        for aware in [false, true] {
            finder.junctionAwareCandidates = aware
            for i in 0...repeats {
                let c0 = cpuMs()
                let res = try finder.stopsAlongRoute(route: r, query: q, n: 5, maxDetourMin: 10, request: req)
                let cpu = cpuMs() - c0
                if i > 0 { total[aware, default: []].append(cpu); if aware { cand.append(res.timing.candidatesMs); det.append(res.timing.detoursMs) } }
                if i == repeats { results[aware, default: []].append(res) }
            }
        }
        let old = results[false]![0], new = results[true]![0]
        let oldIds = Set(old.stops.map(\.id)), gained = new.stops.filter { !oldIds.contains($0.id) }
        let changed = gained.isEmpty ? "no" : "yes: " + gained.map { "\($0.name) +\($0.detour_real_min)" }.joined(separator: ", ")
        let top = new.stops.first.map { "\($0.name) +\($0.detour_real_min)" } ?? "none"
        print(String(format: "| %@ | %.1f | %@ | %d / %d | %d | %@ | %.0f / %.0f | %.0f | %.0f | %.0f / %.0f | %@ |", name, r.distance_m / 1000, qn, old.candidates, new.candidates, new.reachable, top,
                     pct(total[false]!, 0.5), pct(total[true]!, 0.5), pct(total[true]!, 0.95), total[true]!.max()!, pct(cand, 0.5), pct(det, 0.5), changed))
    }
}
