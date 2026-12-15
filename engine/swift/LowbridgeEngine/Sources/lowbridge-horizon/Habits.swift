// lowbridge-horizon habits: does learning from the driver's own trips raise the main-path accuracy? (LB-048)
//   lowbridge-horizon habits <graph> [--drivers N] [--seed S] [--k 1,2,4,8] [--out file.json]
// Each simulated driver has six habitual routes (home to work and back, home to two other places and back); half go
// through a personal waypoint, so they are not the fastest route and take turns the rules do not expect. The driver
// repeats the routes over 12 visits; one visit in five takes one of two other routes between the same places instead
// (traffic, an errand), so the counts at some junctions are mixed. A one-off trip to a random place follows each visit. The history is trained
// through `JunctionRecorder` (the code the app runs) on the first t visits (t = 0, 1, 2, 5, 10) and the horizon is then
// tested on the last two visits of every route ("habit") and on twelve trips that the driver never made, from home, work or the other
// places to somewhere 3-15 km away ("unseen": the same roads near home, other routes). t = 0 is the rule weights alone (an empty history), the baseline.
// Same fixes and junction rule as `eval`: one matched fix per second at the graph speed, a junction has two or more
// allowed ways forward, and the prediction is the main path's continuation in the last state before the junction.
import Foundation
import LowbridgeEngine
import LowbridgeHorizon

private struct HTally { var n = 0, hit = 0
    mutating func add(_ h: Bool) { n += 1; hit += h ? 1 : 0 }
    var pct: Double { n > 0 ? (1000 * Double(hit) / Double(n)).rounded() / 10 : 0 }
    var json: [String: Any] { ["junctions": n, "main_path_taken": n > 0 ? Double(hit) / Double(n) : 0] } }

func runHabits(_ a: [String]) throws {
    func opt(_ k: String) -> String? { a.firstIndex(of: k).map { a[$0 + 1] } }
    let g = try Graph(path: a[2])
    let drivers = Int(opt("--drivers") ?? "20")!, seed = UInt64(opt("--seed") ?? "1")!
    let ks = (opt("--k") ?? "2").split(separator: ",").map { Double($0)! }
    var rng = Rng(s: seed)
    let router = Router(graph: g), config = HorizonConfig()
    let trainSizes = [0, 1, 2, 5, 10], visits = 12

    var cells: [Int: [Int]] = [:]
    func cell(_ p: (lat: Double, lon: Double)) -> Int { Int(p.lat / 0.05) * 100_000 + Int(p.lon / 0.05) }
    for u in 0..<g.nodeCount where !g.outEdges(u).isEmpty { cells[cell(g.coord(node: u)), default: []].append(u) }
    let keys = cells.keys.sorted()
    func near(_ u: Int) -> Int? {  // a node 3-15 km (straight line) from u
        let c = g.coord(node: u), k0 = cell(c)
        for _ in 0..<30 {
            guard let l = cells[k0 + (rng.int(5) - 2) * 100_000 + rng.int(5) - 2] else { continue }
            let v = l[rng.int(l.count)], d = metres(c, g.coord(node: v))
            if d > 3000 && d < 15000 { return v }
        }
        return nil
    }
    func leg(_ u: Int, _ v: Int) -> [Int]? { router.route(from: u, to: v).map(\.edges) }
    /// The route u -> v, through the waypoint w when given. nil when it is not a plain drive (a U-turn at the waypoint).
    func trip(_ u: Int, _ v: Int, via w: Int? = nil) -> [Int]? {
        guard let w = w else { return leg(u, v).flatMap { $0.count >= 5 ? $0 : nil } }
        guard let x = leg(u, w), let y = leg(w, v), let l = x.last, let f = y.first, g.twin(l) != f else { return nil }
        return x + y
    }
    func randomTrip() -> [Int]? {
        let u = cells[keys[rng.int(keys.count)]]!.randomElement(using: &rng)!
        return near(u).flatMap { trip(u, $0) }
    }

    /// Main path = road taken, per junction of the drive: (turn of 30 degrees or more, hit).
    func run(_ edges: [Int], history: DrivingHistory?, k: Double) -> [(turn: Bool, hit: Bool)] {
        var startDm = [0]; for e in edges { startDm.append(startDm.last! + Int((g.lengthM(e) * 10).rounded())) }
        struct J { var dm: Int, node: Int, taken: Int, turn: Bool }
        var js: [J] = []
        for i in 1..<edges.count {
            let x = edges[i - 1], b = edges[i], tw = g.twin(x)
            let outs = g.outEdges(g.target(x)).filter { $0 != tw }
            guard outs.filter({ o in !g.bansTurn(x, o) { k in i - 1 - k >= 0 ? edges[i - 1 - k] : nil } }).count >= 2 else { continue }
            var t = brg(g.shape(b), end: false) - brg(g.shape(x), end: true); t = t > 180 ? t - 360 : t < -180 ? t + 360 : t
            js.append(J(dm: startDm[i], node: g.target(x), taken: b, turn: abs(t) >= 30))
        }
        var fx: [(e: Int, i: Int, off: Double)] = []
        var t = 0.0, kk = 0, tEdge = 0.0
        while kk < edges.count {
            let dur = Double(g.weightMs(edges[kk])) / 1000
            if t < tEdge + dur { fx.append((edges[kk], kk, g.lengthM(edges[kk]) * (t - tEdge) / dur)); t += 1 } else { tEdge += dur; kk += 1 }
        }
        let h = Horizon(graph: g, config: config)
        h.history = history; h.historyK = k
        var rec = [Bool?](repeating: nil, count: js.count), next = 0, out: [(Bool, Bool)] = []
        let t0 = Date(timeIntervalSince1970: 1_797_400_000)
        for (n, f) in fx.enumerated() {
            let carDm = startDm[f.i] + Int((f.off * 10).rounded())
            _ = h.update(fix: MatchedFix(edge: f.e, edge_offset_m: f.off, speed_mps: 0, time: t0.addingTimeInterval(Double(n))))
            while next < js.count && js[next].dm < carDm {
                if n > 0, let r = rec[next] { out.append((js[next].turn, r)) }
                next += 1
            }
            guard let pos = h.store.position, let mp = h.store.mainPath else { continue }
            var j = next
            while j < js.count && js[j].dm - carDm <= Int(config.ahead_m * 10) {
                let want = pos.offset_m + Double(js[j].dm - carDm) / 10
                rec[j] = mp.junctions.first { $0.node == js[j].node && abs($0.offset_m - want) < 1 }
                    .map { $0.branches.first { $0.continuation }!.edge == js[j].taken } ?? false
                j += 1
            }
        }
        return out
    }

    // key: "k=2 t=5 habit all"
    var tally: [String: HTally] = [:]
    var made = 0, tries = 0, junctionsTrained = 0
    while made < drivers && tries < drivers * 20 {
        tries += 1
        // Routes: home to work, to two other places, and back.
        let home = cells[keys[rng.int(keys.count)]]!.randomElement(using: &rng)!
        guard let work = near(home), let p1 = near(home), let p2 = near(home) else { continue }
        var routes: [[[Int]]] = []  // per route: the habit, then two other ways between the same places
        for place in [work, p1, p2] {
            for (u, v) in [(home, place), (place, home)] {
                let w = rng.int(2) == 0 ? near(u) : nil  // half the routes go through a personal waypoint
                guard let r = trip(u, v, via: w) ?? trip(u, v) else { break }
                routes.append([r] + (0..<2).map { _ in near(u).flatMap { trip(u, v, via: $0) } ?? r })
            }
        }
        guard routes.count == 6 else { continue }
        let oneOffs = (0..<visits).compactMap { _ in randomTrip() }
        // Trips the driver never made, on the same side of town: from home, work or the other places to somewhere near them.
        let unseen = (0..<12).compactMap { _ -> [Int]? in let o = [home, work, p1, p2][rng.int(4)]; return near(o).flatMap { trip(o, $0) } }
        guard oneOffs.count == visits, unseen.count == 12 else { continue }
        made += 1
        // The route driven by each visit: the habit, or one visit in five another way.
        let plan = (0..<visits).map { _ in routes.map { _ in rng.int(5) == 0 ? 1 + rng.int(2) : 0 } }
        func visit(_ v: Int) -> [[Int]] { routes.indices.map { routes[$0][plan[v][$0]] } }
        for t in trainSizes {
            var hist = DrivingHistory()
            for v in 0..<t {
                for r in visit(v) + [oneOffs[v]] {
                    var rec = JunctionRecorder()
                    for e in r { rec.observe(edge: e, graph: g).forEach { hist.record($0); junctionsTrained += 1 } }
                }
            }
            for k in (t == 0 ? [ks[0]] : ks) {
                for (set, drives) in [("habit", visit(10) + visit(11)), ("unseen", unseen)] {  // habit: the last two visits
                    for d in drives {
                        for r in run(d, history: t == 0 ? nil : hist, k: k) {
                            for grp in ["all", r.turn ? "turn" : "straight"] { tally["k=\(t == 0 ? 0 : k) t=\(t) \(set) \(grp)", default: HTally()].add(r.hit) }
                        }
                    }
                }
            }
        }
    }
    var table: [String: Any] = [:]
    print("drivers \(made), seed \(seed), junctions recorded while training \(junctionsTrained)")
    print("k  t  set     all%    turns%   (junctions all / turns)")
    for k in [0.0] + ks {
        for t in trainSizes where (k == 0) == (t == 0) {
            for set in ["habit", "unseen"] {
                let all = tally["k=\(k) t=\(t) \(set) all"] ?? HTally(), turn = tally["k=\(k) t=\(t) \(set) turn"] ?? HTally()
                print(String(format: "%-3g %-2d %-7@ %6.1f  %6.1f   (%d / %d)", k, t, set as NSString, all.pct, turn.pct, all.n, turn.n))
            }
        }
    }
    for (key, v) in tally { table[key] = v.json }
    let out: [String: Any] = ["drivers": made, "seed": seed, "visits": visits, "train_sizes": trainSizes, "ks": ks,
                              "max_total": DrivingHistory.maxTotal, "results": table]
    if let p = opt("--out") { try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: p)) }
}
