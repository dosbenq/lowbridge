// Alternative routes (LB-050), penalty method: search again with the edges of every route found so far made
// `penalty` times slower, and keep a candidate only if, in real (unpenalised) time, it is
//   - not absurd: under `maxStretch` x the best route's time;
//   - meaningfully different: it shares under `maxShare` of its length (or of the other route's, whichever is
//     shorter) with the best route and with every alternative kept so far;
//   - locally sensible: every stretch where it leaves the best route at node a and rejoins it at b takes under
//     `maxStretch` x the best route's own a->b time (a short jog around a penalised road fails this), and it
//     never doubles back onto the edge it came along.
// The search, its turn restrictions and the vehicle filter are unchanged: only `SearchOptions.costs` differs.
import Foundation

/// The acceptance rules above. `localStretch` is the stretch allowed for one detour from the best route (and, for routes over
/// `longRouteS`, `longLocalStretch`): a long trip's other way round is rarely within 1.3 times the best route's time over the
/// whole stretch where the two differ (NAV-2: no alternative was found between Chicago and Milwaukee at 1.3).
public struct AlternativeRules {
    public var maxStretch = 1.3, maxShare = 0.7, penalty = 1.4, localStretch = 1.3
    public var longRouteS = 1800.0, longLocalStretch = 1.6, longMaxShare = 0.85  // NAV-2: measured on Chicago to Milwaukee (results/nav/NAV-2.md)
    public init() {}
}
extension Engine { nonisolated(unsafe) public static var alternativeRules = AlternativeRules() }
let maxStretch = 1.3
let maxAltSearches = 8  // searches beyond the best route, accepted or not

extension Engine {
    /// Up to `n` alternatives to `best`. `fs`/`bs`: the search's edge seeds (their costs hold the partial first
    /// and last edges and any start-heading penalty); `run`: the search; `finish`: turns a result into a Route.
    func alternatives(_ n: Int, best: SearchResult, bestDuration: Double, _ o: SearchOptions, fs: [(Int, Int64)], bs: [(Int, Int64)],
                      run: (SearchOptions) -> SearchResult?, finish: (SearchResult) -> Route) throws -> [Route] {
        let g = graph, rules = Engine.alternativeRules, maxStretch = rules.maxStretch, penalty = rules.penalty
        guard best.edges.count > 1 else { return [] }
        let sc = o.searchCosts ?? o.costs, w = sc?.wt ?? g.wt  // what the search minimises: travel time plus any avoid penalty
        let first = Dictionary(fs, uniquingKeysWith: min), last = Dictionary(bs, uniquingKeysWith: min)
        /// Real cost per edge of a path, the way the search counts it (with turn costs: the turn into each edge counts in it).
        func costs(_ p: [Int]) -> [Int64] {
            let tc = o.turns?.pathTurns(p)
            return p.indices.map { i in (i == 0 ? first[p[0]] ?? Int64(w[p[0]]) : i == p.count - 1 ? last[p[i]] ?? Int64(w[p[i]]) : Int64(w[p[i]])) + (tc?[i] ?? 0) }
        }
        func length(_ p: [Int]) -> Double { p.reduce(0) { $0 + g.lengthM($1) } }
        let bestCost = costs(best.edges), bestTotal = bestCost.reduce(0, +)
        let maxShare = Double(bestTotal) > rules.longRouteS * 1000 ? rules.longMaxShare : rules.maxShare  // the two ends of a long trip are shared
        let localStretch = Double(bestTotal) > rules.longRouteS * 1000 ? rules.longLocalStretch : rules.localStretch
        var at: [Int: Int64] = [g.source(best.edges[0]): 0], sum: Int64 = 0  // best route: cost from the start to each node
        for (e, c) in zip(best.edges, bestCost) { sum += c; at[g.target(e)] = at[g.target(e)] ?? sum }
        let onBest = Set(best.edges)

        /// nil: too slow, and the caller stops: penalties only grow, so later candidates are rarely faster (on 200 NC trips
        /// this stop loses 5 of 329 alternatives and saves about 40% of the time).
        func acceptable(_ p: [Int], _ kept: [(Set<Int>, Double)]) -> Bool? {
            let c = costs(p), total = c.reduce(0, +)
            guard Double(total) < maxStretch * Double(bestTotal) else { return nil }
            guard p.count > 1 else { return false }
            for i in 1..<p.count where g.twin(p[i - 1]) == p[i] { return false }  // U-turn mid-route
            let len = length(p)
            for (s, l) in kept where p.reduce(0.0, { s.contains($1) ? $0 + g.lengthM($1) : $0 }) >= maxShare * min(len, l) { return false }
            // Detours off the best route: [i, j) is a run of edges not on it.
            var i = 0
            while i < p.count {
                if onBest.contains(p[i]) { i += 1; continue }
                var j = i, dev: Int64 = 0
                while j < p.count && !onBest.contains(p[j]) { dev += c[j]; j += 1 }
                let a: Int64? = i == 0 ? 0 : at[g.source(p[i])], b = j == p.count ? bestTotal : at[g.target(p[j - 1])]
                guard let a, let b, b > a, Double(dev) < localStretch * Double(b - a) else { return false }
                i = j
            }
            return true
        }

        // Penalised weights in both CSR orders (the backward search reads revW).
        var wt = w, rw = sc?.revW ?? g.revW
        func slow(_ e: Int) {
            wt[e] = UInt32(min(Double(wt[e]) * penalty, Double(UInt32.max / 4)))
            let v = Int(g.tgt[e])
            for j in Int(g.revFirst[v])..<Int(g.revFirst[v + 1]) where g.revEdge[j] == e { rw[j] = wt[e] }
        }
        var kept: [(Set<Int>, Double)] = [(onBest, length(best.edges))], out: [SearchResult] = [], seen: Set<[Int]> = [best.edges]
        best.edges.forEach(slow)
        for _ in 0..<maxAltSearches where out.count < n {
            if o.cancel?.isCancelled == true { throw RouteError.cancelled }  // between searches; the search loop polls too (#155)
            var po = o
            po.searchCosts = EdgeCosts(wt: wt, revW: rw, band: "", tripConstantS: 0)
            guard let r = run(po) else { if o.cancel?.isCancelled == true { throw RouteError.cancelled }; break }
            po.searchCosts = nil  // drop the arrays' second reference before they are changed again
            guard seen.insert(r.edges).inserted else { break }  // penalties no longer move the route
            r.edges.forEach(slow)
            guard let ok = acceptable(r.edges, kept) else { break }
            if ok {
                kept.append((Set(r.edges), length(r.edges)))
                out.append(SearchResult(costMs: costs(r.edges).reduce(0, +), edges: r.edges, settled: r.settled))
            }
        }
        // The tests above use search costs, which may hold avoid or start-heading penalties; check the reported times too.
        var routes: [Route] = []
        for r in out.sorted(by: { $0.costMs < $1.costMs }) {
            if o.cancel?.isCancelled == true { throw RouteError.cancelled }
            routes.append(finish(r))
        }
        return routes.filter { $0.duration_s < maxStretch * bestDuration }
    }
}
