// lowbridge-horizon: horizon accuracy and per-fix cost on simulated drives (LB-043, results/m5/LB-043.md).
//   lowbridge-horizon habits <graph> [--drivers N] [--seed S] [--k 1,2,4,8] [--out f]   (LB-048, Habits.swift)
//   lowbridge-horizon eval <graph> [--drives N] [--seed S] [--out file.json] [--w name=value ...]
// Drives are fastest routes between random nodes 3-15 km apart (Router, turn restrictions on), driven at the
// graph speed with one matched fix per second (edge + offset, no matcher noise). Each drive runs twice: free
// (no route) and with the drive as the route. At every junction with two or more allowed ways forward, the
// prediction is the main path's continuation in the last horizon state before the car reaches the junction.
// Weights: --w sameRoad=3 --w ontoRamp=0.5 --w routeProbability=0.9 --w class=1,1,.8,.6,.5,.35,.3,.1,.08,.03
//          --w angle=20:1,45:.6,120:.35,160:.15,180:.05
import Foundation
import LowbridgeEngine
import LowbridgeHorizon

/// Thread CPU time in ns. `clock_gettime_nsec_np` is Apple-only; Linux uses `clock_gettime`.
func threadCPUNanos() -> UInt64 {
    #if canImport(Darwin)
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    #else
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
    #endif
}

struct Rng: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) } }

let a = CommandLine.arguments
if a.count >= 3, a[1] == "habits" { try runHabits(a); exit(0) }  // LB-048, Habits.swift
guard a.count >= 3, a[1] == "eval" else { print("usage: lowbridge-horizon eval <graph> [--drives N] [--seed S] [--out f] [--w k=v]"); exit(2) }
func opt(_ k: String) -> String? { a.firstIndex(of: k).map { a[$0 + 1] } }
let g = try Graph(path: a[2])
let drives = Int(opt("--drives") ?? "200")!
var rng = Rng(s: UInt64(opt("--seed") ?? "1")!)
var w = BranchWeights()
for (i, x) in a.enumerated() where x == "--w" {
    let kv = a[i + 1].split(separator: "="), v = String(kv[1])
    switch kv[0] {
    case "sameRoad": w.sameRoad = Double(v)!
    case "ontoRamp": w.ontoRamp = Double(v)!
    case "routeProbability": w.routeProbability = Double(v)!
    case "class": w.roadClass = v.split(separator: ",").map { Double($0)! }
    case "angle": w.angle = v.split(separator: ",").map { let p = $0.split(separator: ":"); return (Double(p[0])!, Double(p[1])!) }
    default: fatalError("unknown weight \(kv[0])")
    }
}
let config = HorizonConfig()

// Destination sampling: nodes bucketed in 0.05-degree cells.
var cells: [Int: [Int]] = [:]  // keys sorted below, so a seed gives the same drives
func cell(_ p: (lat: Double, lon: Double)) -> (Int, Int) { (Int(p.lat / 0.05), Int(p.lon / 0.05)) }
for u in 0..<g.nodeCount where !g.outEdges(u).isEmpty { let c = cell(g.coord(node: u)); cells[c.0 * 100_000 + c.1, default: []].append(u) }
func metres(_ p: (lat: Double, lon: Double), _ q: (lat: Double, lon: Double)) -> Double {
    let c = cos(p.lat * .pi / 180), dx = (p.lon - q.lon) * 111_320 * c, dy = (p.lat - q.lat) * 110_574
    return (dx * dx + dy * dy).squareRoot()
}
func brg(_ pts: [(lat: Double, lon: Double)], end: Bool) -> Double {
    let (p, q) = end ? (pts[pts.count - 2], pts[pts.count - 1]) : (pts[0], pts[1])
    return atan2((q.lon - p.lon) * cos(p.lat * .pi / 180), q.lat - p.lat) * 180 / .pi
}

struct Junction { var dm: Int, node: Int, taken: Int, cls: Int, angle: Double, sameRoad: Bool }
struct Outcome { var hit: Bool, covered: Bool, pTaken: Double, seen: Bool, after: String }
struct Tally { var n = 0, hit = 0, covered = 0, seen = 0; var logp = 0.0
    mutating func add(_ o: Outcome) { n += 1; hit += o.hit ? 1 : 0; covered += o.covered ? 1 : 0; seen += o.seen ? 1 : 0; logp += log(max(o.pTaken, 1e-3)) }
    var json: [String: Any] { ["junctions": n, "main_path_taken": n > 0 ? Double(hit) / Double(n) : 0, "path_built_for_taken": n > 0 ? Double(covered) / Double(n) : 0,
                               "seen_on_main_path": n > 0 ? Double(seen) / Double(n) : 0, "mean_log_p_taken": n > 0 ? logp / Double(n) : 0] } }

let keys = cells.keys.sorted()
let router = Router(graph: g)
var results: [String: [String: Tally]] = ["free": [:], "route": [:]]
var after: [String: [String: Int]] = ["free": [:], "route": [:]]
var steadyNs: [String: [Double]] = ["free": [], "route": []], resetNs: [String: [Double]] = ["free": [], "route": []]
var cpuNs: [String: [Double]] = ["free": [], "route": []]
var violations: [String: Int] = [:], checks = 0
var msgCount: [String: Int] = [:], fixes = 0, km = 0.0, done = 0, tries = 0
let classGroup = ["motorway/trunk", "motorway/trunk", "primary/secondary", "primary/secondary", "tertiary/unclassified", "tertiary/unclassified",
                  "residential/service", "residential/service", "residential/service", "residential/service"]

while done < drives && tries < drives * 50 {
    tries += 1
    let u = cells[keys[rng.int(keys.count)]]!.randomElement(using: &rng)!
    let cu = cell(g.coord(node: u))
    guard let near = cells[(cu.0 + rng.int(5) - 2) * 100_000 + cu.1 + rng.int(5) - 2] else { continue }
    let v = near[rng.int(near.count)], d = metres(g.coord(node: u), g.coord(node: v))
    guard d > 3000, d < 15000, let r = router.route(from: u, to: v), r.edges.count >= 5 else { continue }
    let edges = r.edges
    var startDm = [0]; for e in edges { startDm.append(startDm.last! + Int((g.lengthM(e) * 10).rounded())) }
    // Junctions along the drive.
    var js: [Junction] = []
    for i in 1..<edges.count {
        let a = edges[i - 1], b = edges[i], tw = g.twin(a)
        let outs = g.outEdges(g.target(a)).filter { $0 != tw }
        let allowed = outs.filter { x in !g.bansTurn(a, x) { k in i - 1 - k >= 0 ? edges[i - 1 - k] : nil } }
        guard allowed.count >= 2 else { continue }
        let la = g.label(a), lb = g.label(b)
        let same = (!la.name.isEmpty && la.name == lb.name) || !Set(la.ref.split(separator: ";")).isDisjoint(with: Set(lb.ref.split(separator: ";")))
        var t = brg(g.shape(b), end: false) - brg(g.shape(a), end: true); t = t > 180 ? t - 360 : t < -180 ? t + 360 : t
        js.append(Junction(dm: startDm[i], node: g.target(a), taken: b, cls: Int(g.roadClass(a)), angle: t, sameRoad: same))
    }
    // Fixes: one per second at the graph speed.
    var fx: [(e: Int, i: Int, off: Double)] = []
    var t = 0.0, k = 0, tEdge = 0.0
    while k < edges.count {
        let dur = Double(g.weightMs(edges[k])) / 1000
        if t < tEdge + dur { fx.append((edges[k], k, g.lengthM(edges[k]) * (t - tEdge) / dur)); t += 1 } else { tEdge += dur; k += 1 }
    }
    guard fx.count > 1 else { continue }
    done += 1; fixes += fx.count; km += Double(startDm.last!) / 10_000
    for mode in ["free", "route"] {
        let h = Horizon(graph: g, config: config, weights: w)
        if mode == "route" { _ = h.setRoute(HorizonRoute(edges: edges)) }
        var rec = [Outcome?](repeating: nil, count: js.count), next = 0, replay = HorizonStore()
        let t0 = Date(timeIntervalSince1970: 1_797_400_000)
        defer { violations["store errors", default: 0] += h.storeErrors }
        for (n, f) in fx.enumerated() {
            let carDm = startDm[f.i] + Int((f.off * 10).rounded())
            let s = DispatchTime.now().uptimeNanoseconds, c = threadCPUNanos()
            let msgs = h.update(fix: MatchedFix(edge: f.e, edge_offset_m: f.off, speed_mps: 0, time: t0.addingTimeInterval(Double(n))))
            let ns = Double(DispatchTime.now().uptimeNanoseconds - s), cpu = Double(threadCPUNanos() - c)
            // Replay into a separate store, and check the spec invariants on every reset or switch and every 10th fix.
            for m in msgs { do { try replay.apply(m) } catch { violations["replay: \(error)", default: 0] += 1 } }
            if msgs.count > 2 || n % 10 == 0 {
                checks += 1
                for v in replay.invariantViolations() { violations[v.components(separatedBy: ": ").last!, default: 0] += 1 }
                if replay.snapshot != h.store.snapshot { violations["replay differs", default: 0] += 1 }
            }
            let reset = msgs.first { $0.type == "reset" }.flatMap { m -> String? in if case .reset(let r) = m.body { return r.reason }; return nil }
            if reset == nil { steadyNs[mode]!.append(ns); cpuNs[mode]!.append(cpu) } else { resetNs[mode]!.append(ns) }
            for m in msgs { msgCount["\(mode).\(m.type)", default: 0] += 1 }
            if let r = reset { msgCount["\(mode).reset.\(r)", default: 0] += 1 }
            // Junctions crossed by this fix: what happened.
            while next < js.count && js[next].dm < carDm {
                if n > 0, var o = rec[next] {
                    o.after = reset.map { "reset_" + $0 } ?? (msgs.contains { $0.type == "branch_switch" } ? "branch_switch" : "stayed_on_main")
                    let key = o.hit ? "hit" : "miss"
                    after[mode]!["\(key).\(o.after)", default: 0] += 1
                    let j = js[next]
                    for grp in ["all", "class:" + (j.cls < 10 ? classGroup[j.cls] : "other"), j.sameRoad ? "taken:same_road" : "taken:other_road",
                                abs(j.angle) < 30 ? "taken:straight" : "taken:turn"] { results[mode]![grp, default: Tally()].add(o) }
                }
                next += 1
            }
            // Predictions for the junctions ahead, from the current state.
            guard let pos = h.store.position, let mp = h.store.mainPath else { continue }
            var j = next
            while j < js.count && js[j].dm - carDm <= Int(config.ahead_m * 10) {
                let want = pos.offset_m + Double(js[j].dm - carDm) / 10
                if let hj = mp.junctions.first(where: { $0.node == js[j].node && abs($0.offset_m - want) < 1 }) {
                    let c = hj.branches.first { $0.continuation }!, tb = hj.branches.first { $0.edge == js[j].taken }
                    rec[j] = Outcome(hit: c.edge == js[j].taken, covered: tb?.path_id != nil, pTaken: tb?.probability ?? 0, seen: true, after: "")
                } else {
                    rec[j] = Outcome(hit: false, covered: false, pTaken: 0, seen: false, after: "")
                }
                j += 1
            }
        }
    }
}

func pct(_ xs: [Double]) -> [String: Double] {
    let s = xs.sorted(); func q(_ p: Double) -> Double { s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] / 1e6 }
    return ["n": Double(s.count), "p50_ms": q(0.5), "p95_ms": q(0.95), "p99_ms": q(0.99), "p99.9_ms": q(0.999), "max_ms": (s.last ?? 0) / 1e6,
            "over_5ms": Double(s.filter { $0 > 5e6 }.count),
            "mean_ms": s.isEmpty ? 0 : s.reduce(0, +) / Double(s.count) / 1e6]
}
let out: [String: Any] = [
    "drives": done, "fixes": fixes, "km": (km * 10).rounded() / 10, "seed": opt("--seed") ?? "1", "weights": a.filter { $0.contains("=") },
    "accuracy": results.mapValues { $0.mapValues(\.json) }, "outcome_at_junction": after,
    "cost_steady": steadyNs.mapValues(pct), "cpu_steady": cpuNs.mapValues(pct), "invariant_checks": checks, "violations": violations, "cost_reset": resetNs.mapValues(pct), "messages": msgCount,
]
let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
if let p = opt("--out") { try data.write(to: URL(fileURLWithPath: p)) }
print(String(decoding: data, as: UTF8.self))
