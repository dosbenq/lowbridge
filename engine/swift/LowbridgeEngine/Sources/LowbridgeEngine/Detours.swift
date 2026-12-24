// Detour times to many points at once (LB-063, docs/interfaces/along_route.md).
//
// detour(P) = time(start -> ... -> A -> P -> B -> ... -> end) - time(route), minimised over every pair of route nodes A, B.
// That equals `route(waypoints: [P])` minus the route's own time when the route is a shortest path. It is computed with
// two searches, however many points there are:
//   forward:  seeds = each route node i at its time on the route t(i); F(P) = min_i t(i) + d(i -> P)
//   backward: seeds = each route node j at the time left after it, T - t(j); B(P) = min_j d(P -> j) + T - t(j)
//   detour(P) = F(P) + B(P) - T
// Seeds are route edges (not nodes) so turn bans hold where the detour leaves and rejoins. With `options.intersection_costs` (LB-094)
// the passes are edge-based like SearchTurns.swift: state n + e is "arrived over e" (forward) or "about to leave over e" (backward),
// every turn pays `turnMs` (the route's own turns are in t(i) and T), and a point's cost over an edge includes the turn into it. Each search carries the time
// spent off the route in its heap entry and does not expand past `maxDetourS` of it: a prune (a stop reachable only
// along a long parallel road can be overestimated), not a bound on the answer. A search ends when every point it can
// reach has its final cost.
import Foundation

public struct Detour: Equatable {
    /// Index into the `points` the caller passed.
    public var index: Int
    /// Added driving time in seconds (>= 0): time of the route through the point minus the route's time. Penalties of
    /// `avoid_*` options are part of it, as they are of the search.
    public var detour_s: Double
    /// Added clock time in seconds: the same detour path timed with the real edge times, without `avoid_*` penalties (the search
    /// cost can only be larger). Equal to `detour_s` when no avoid option is on. Use this for display; `detour_s` is what ranks.
    public var detour_real_s: Double
    /// Metres from the route start (or the window start) where the detour leaves the route / rejoins it. Equal for a point on the route.
    public var leave_along_m: Double, rejoin_along_m: Double
    /// Where the point sits on the road network, and how far from the given coordinate.
    public var snapped: Coordinate, snap_distance_m: Double
    /// The point is on the route itself (detour 0).
    public var on_route: Bool
}

struct DetourHit { var cost = INF, state = -1, edge = -1, root = -1, real: Int64 = 0 }
struct DEntry { var key: Int64; var state: UInt32; var off: UInt32 }

struct DHeap {
    var a: [DEntry] = []
    var isEmpty: Bool { a.isEmpty }
    mutating func push(_ e: DEntry) {
        a.append(e)
        var i = a.count - 1
        while i > 0 { let p = (i - 1) >> 1; if a[p].key <= e.key { break }; a[i] = a[p]; i = p }
        a[i] = e
    }
    mutating func pop() -> DEntry {
        let top = a[0], last = a.removeLast(), n = a.count
        if n > 0 {
            var i = 0
            while true {
                var c = 2 * i + 1
                if c >= n { break }
                if c + 1 < n && a[c + 1].key < a[c].key { c += 1 }
                if a[c].key >= last.key { break }
                a[i] = a[c]; i = c
            }
            a[i] = last
        }
        return top
    }
}

extension Router {
    /// One-to-many Dijkstra from edge seeds (forward over `fwdFirst`, or backward over the reverse CSR). `targets`: edge id ->
    /// (candidate, fraction of the edge) pairs; a candidate's cost is recorded when its edge is relaxed: the state's label plus
    /// weight x fraction. Returns each candidate's cheapest cost, the state and edge it came over, and the route edge
    /// (seed) at the root of that path.
    func detourPass(forward: Bool, seeds: [(state: Int, edge: Int, cost: Int64, real: Int64)], targets: [Int: [(ci: Int, frac: Double)]], candidates: Int,
                    budgetMs: Int64, real realWt: [UInt32], _ o: SearchOptions, tmark: UnsafeMutablePointer<Bool>) throws -> [DetourHit] {
        guard let T = o.turns else {
            return try detourPass(forward: forward, seeds: seeds, targets: targets, candidates: candidates, budgetMs: budgetMs, real: realWt, o, tmark: tmark, turn: nil)
        }
        ensureCapacity(n + g.edgeCount)
        return try g.src.withUnsafeBufferPointer { sr in try g.tgt.withUnsafeBufferPointer { tg in
            try detourPass(forward: forward, seeds: seeds, targets: targets, candidates: candidates, budgetMs: budgetMs, real: realWt, o, tmark: tmark,
                           turn: T.fn(src: sr.baseAddress!, tgt: tg.baseAddress!))
        } }
    }

    private func detourPass(forward: Bool, seeds: [(state: Int, edge: Int, cost: Int64, real: Int64)], targets: [Int: [(ci: Int, frac: Double)]], candidates: Int,
                            budgetMs: Int64, real realWt: [UInt32], _ o: SearchOptions, tmark: UnsafeMutablePointer<Bool>, turn: TurnFn?) throws -> [DetourHit] {
        let n = n, hgv = o.hgv, useR = o.turnRestrictions && !g.restrPairs.isEmpty
        let useSkip = !o.blocked.isEmpty, cancel = o.cancel
        let sc = o.searchCosts ?? o.costs, wts = sc?.wt ?? g.wt, rws = sc?.revW ?? g.revW
        for e in o.blocked { skip[Int(e)] = true }
        for r in o.inactiveRestrictions { inactive[r] = true }
        for k in targets.keys { tmark[k] = true }
        let lab = forward ? df : db, pS = forward ? pfS : pbS, pE = forward ? pfE : pbE
        // Edge states (turn costs): state n + e stands for edge e, and the edge buffers stay at the node-based size (#198), so they
        // hold nothing for it and the edge is read from the state.
        let edgeSt = turn != nil
        edgeStates = edgeSt  // `banned` walks the parent chain and must read the edge from the state too (`pfE` / `pbE` end at the node-based size)
        @inline(__always) func eOf(_ s: Int) -> UInt32 { edgeSt && s >= n ? UInt32(s - n) : pE[s] }
        @inline(__always) func setE(_ s: Int, _ e: UInt32) { if !(edgeSt && s >= n) { pE[s] = e } }
        var heap = DHeap(), touched: [UInt32] = [], hits = [DetourHit](repeating: DetourHit(), count: candidates)
        defer {
            for s in touched { let i = Int(s); lab[i] = INF; pS[i] = NONE; setE(i, NONE) }
            for e in o.blocked { skip[Int(e)] = false }
            for r in o.inactiveRestrictions { inactive[r] = false }
            for k in targets.keys { tmark[k] = false }
            edgeStates = false
        }
        var seedReal: [Int: Int64] = [:]  // real (clock) cost of the seed that won each seed state
        for (x, e, c, rc) in seeds where c < lab[x] && !(useSkip && e != Int(NONE) && skip[e]) {
            if lab[x] == INF { touched.append(UInt32(x)) }
            seedReal[x] = rc
            lab[x] = c; setE(x, UInt32(e)); pS[x] = NONE
            heap.push(DEntry(key: c, state: UInt32(x), off: 0))
        }
        var unreached = Set(targets.values.flatMap { $0.map(\.ci) }).count, maxHit = INF, settled = 0
        func record(_ k: Int, _ d: Int64, _ tc: Int64, _ w: UInt32, _ x: Int) {
            for (ci, frac) in targets[k]! {
                let c = d + tc + Int64((Double(w) * frac).rounded())
                if c < hits[ci].cost {
                    if hits[ci].cost == INF { unreached -= 1 }
                    hits[ci].cost = c; hits[ci].state = x; hits[ci].edge = k
                    hits[ci].real = tc + Int64((Double(realWt[k]) * frac).rounded())  // the last edge's real time; the path's is added below
                }
            }
        }
        while !heap.isEmpty {
            let top = heap.pop(), x = Int(top.state), d = top.key
            if d > lab[x] { continue }
            settled += 1
            if settled & (CancelToken.pollEvery - 1) == 0 {
                if cancel?.isCancelled == true { throw RouteError.cancelled }
                if unreached == 0 { maxHit = hits.map(\.cost).max() ?? INF }
            }
            if unreached == 0 && d >= maxHit { break }
            let slot = x >= n, a = Int(eOf(x))
            if forward {
                let v = slot ? Int(g.tgt[a]) : x
                for k in Int(g.fwdFirst[v])..<Int(g.fwdFirst[v + 1]) {
                    if useSkip && skip[k] { continue }
                    if slot && (turn == nil || useR && g.restricted[v]) && banned(a, k, x, nil, hgv) { continue }
                    let tc = slot ? turn?(a, k) ?? 0 : 0
                    if tc < 0 { continue }
                    let w = wts[k]
                    if tmark[k] { record(k, d, tc, w, x) }
                    let off = Int64(top.off) + tc + Int64(w)
                    if off > budgetMs { continue }
                    let t = Int(g.tgt[k]), r = useR && g.restricted[t]
                    let y = turn != nil ? n + k : r ? n + Int(g.inSlot[k]) : t
                    let nd = d + tc + Int64(w)
                    if nd < lab[y] {
                        if lab[y] == INF { touched.append(UInt32(y)) }
                        lab[y] = nd; pS[y] = UInt32(x); setE(y, UInt32(k))
                        heap.push(DEntry(key: nd, state: UInt32(y), off: UInt32(off)))
                    }
                }
            } else {
                let u = slot ? Int(g.src[a]) : x
                for j in Int(g.revFirst[u])..<Int(g.revFirst[u + 1]) {
                    let p = Int(g.revEdge[j])
                    if useSkip && skip[p] { continue }
                    if slot && (turn == nil || useR && g.restricted[u]) && banned(p, a, nil, x, hgv) { continue }
                    let tc = slot ? turn?(p, a) ?? 0 : 0
                    if tc < 0 { continue }
                    let w = rws[j]
                    if tmark[p] { record(p, d, tc, w, x) }
                    let off = Int64(top.off) + tc + Int64(w)
                    if off > budgetMs { continue }
                    let z = Int(g.revSrc[j]), r = useR && g.restricted[z]
                    let y = turn != nil ? n + p : r ? n + Int(g.outSlot[p]) : z
                    let nd = d + tc + Int64(w)
                    if nd < lab[y] {
                        if lab[y] == INF { touched.append(UInt32(y)) }
                        lab[y] = nd; pS[y] = UInt32(x); setE(y, UInt32(p))
                        heap.push(DEntry(key: nd, state: UInt32(y), off: UInt32(off)))
                    }
                }
            }
        }
        // The route edge each best path started from: follow the parents to the seed.
        for i in hits.indices where hits[i].cost != INF {
            var s = hits[i].state, root = -1
            while s >= 0 && s != Int(NONE) {
                root = Int(eOf(s))
                if pS[s] == NONE { hits[i].real += seedReal[s] ?? 0; break }
                hits[i].real += Int64(realWt[Int(eOf(s))])  // real time of each edge on the path, not its penalised cost
                let ps = Int(pS[s])
                if let turn, ps >= n { hits[i].real += max(0, forward ? turn(Int(eOf(ps)), Int(eOf(s))) : turn(Int(eOf(s)), Int(eOf(ps)))) }
                s = ps
            }
            hits[i].root = root
        }
        return hits
    }
}

extension Engine {
    /// Added driving time for each of `points` if the driver stops there while following `route` (route.md 1.6: `edge_ids`,
    /// `start_offset_m`). Result `[i]` is nil when point i is not within 500 m of a road, cannot be reached, or costs more than
    /// `maxDetourS`. `request` supplies the vehicle, options and departure time; its origin and destination are not used (default:
    /// the route's ends). `alongRangeM`: only the part of the route between these distances from its start is followed (the
    /// remaining route of a driver who is under way, or one leg of a trip); the detour is measured against that part alone.
    /// Safe to call from several threads; requests run one at a time, like `route`.
    public func detours(route: Route, points: [Coordinate], request: RouteRequest? = nil, maxDetourS: Double,
                        alongRangeM: ClosedRange<Double>? = nil, cancel: CancelToken? = nil) throws -> [Detour?] {
        requestLock.lock(); defer { requestLock.unlock() }
        let g = graph
        guard let E = route.edge_ids, !E.isEmpty, E.allSatisfy({ $0 >= 0 && $0 < g.edgeCount }) else {
            throw RouteError(code: "invalid_request", message: "route has no edge_ids from this graph")
        }
        guard maxDetourS > 0, maxDetourS < 7200 else { throw RouteError(code: "invalid_request", message: "maxDetourS must be 1...7199") }
        let ends = route.geometry.coordinates
        var req = request ?? RouteRequest(origin: Coordinate(lat: ends.first?[1] ?? 0, lon: ends.first?[0] ?? 0),
                                          destination: Coordinate(lat: ends.last?[1] ?? 0, lon: ends.last?[0] ?? 0))
        req.waypoints = nil
        let ctx = RequestContext(cancel: cancel)
        let (departure, _, cm) = try checkedOptions(req, at: nil)
        let setup = try searchSetup(req, ctx, departure: departure, cm: cm, at: nil)
        var o = setup.o
        // The minor-road preference (NAV-3) steers which way the detour goes, as in the route search, but a detour's length is its clock time: unlike an
        // avoided toll road, a back road is not something the driver asked to stay off.
        let clockOnly = !setup.avoid.any && (req.traffic?.closed ?? []).isEmpty
        let wts = (o.searchCosts ?? o.costs)?.wt ?? g.wt
        let realWts = o.costs?.wt ?? g.wt  // clock time: the search cost without avoid penalties
        let router = self.router, m = E.count
        func turnAt(_ k: Int) -> Int64 { k > 0 ? max(0, o.turns?.turnMs(E[k - 1], E[k]) ?? 0) : 0 }  // the turn into route edge k
        func ms(_ e: Int, _ f: Double) -> Int64 { Int64((Double(wts[e]) * f).rounded()) }
        func msReal(_ e: Int, _ f: Double) -> Int64 { Int64((Double(realWts[e]) * f).rounded()) }

        // Route points 0...m: 0 = start (mid-edge), p = node at the end of E[p-1] (1...m-1), m = end (mid-edge).
        let len = E.map { g.lengthM($0) }
        let f0 = len[0] > 0 ? min(max((route.start_offset_m ?? 0) / len[0], 0), 1) : 0
        let covered = len.dropLast().reduce(0, +) - (route.start_offset_m ?? 0)
        let fEnd = len[m - 1] > 0 ? min(max((route.distance_m - covered) / len[m - 1], 0), 1) : 1
        var t = [Int64](repeating: 0, count: m + 1), a = [Double](repeating: 0, count: m + 1), tr = t
        if m == 1 { t[1] = ms(E[0], max(fEnd - f0, 0)); tr[1] = msReal(E[0], max(fEnd - f0, 0)); a[1] = len[0] * max(fEnd - f0, 0) } else {
            t[1] = ms(E[0], 1 - f0); tr[1] = msReal(E[0], 1 - f0); a[1] = len[0] * (1 - f0)
            for k in 1..<(m - 1) { t[k + 1] = t[k] + turnAt(k) + Int64(wts[E[k]]); tr[k + 1] = tr[k] + turnAt(k) + Int64(realWts[E[k]]); a[k + 1] = a[k] + len[k] }
            t[m] = t[m - 1] + turnAt(m - 1) + ms(E[m - 1], fEnd); tr[m] = tr[m - 1] + turnAt(m - 1) + msReal(E[m - 1], fEnd); a[m] = a[m - 1] + len[m - 1] * fEnd
        }
        var ps = 0, pe = m
        if let r = alongRangeM {
            ps = (0...m).first { a[$0] >= r.lowerBound } ?? m
            pe = (0...m).last { a[$0] <= r.upperBound } ?? 0
        }
        guard ps < pe else { return points.map { _ in nil } }
        let total = t[pe] - t[ps], totalReal = tr[pe] - tr[ps]

        // Snap the points. `o.blocked` is the vehicle's closed edges here, as in `compute`.
        var snaps = [Snap?](repeating: nil, count: points.count)
        for (i, c) in points.enumerated() {
            if i & 63 == 0 && ctx.cancelled { throw RouteError.cancelled }
            guard (-90...90).contains(c.lat), (-180...180).contains(c.lon) else { continue }
            snaps[i] = snap(c, o, arriving: true)  // as a stop snaps when the trip is planned through it
        }
        // Destination-only roads stay open at the ends of a leg (VehicleAccess.swift): here the route's ends and every point's road.
        func sides(_ e: Int) -> [Int] { [e] + (g.twin(e).map { [$0] } ?? []) }
        let pointEdges = snaps.compactMap { $0 }.flatMap { sides($0.edge) }
        let closed = VehicleFilter(g, req.vehicle, at: departure).closedDestinationOnly(
            req.vehicle == nil ? condEdges : limitEdges, origin: sides(E[0]) + pointEdges, destination: sides(E[m - 1]) + pointEdges)
        o.blocked.formUnion(closed.subtracting(E.map(UInt32.init)))  // the route's own roads stay open: a closed-in end may use one (#341)
        // Roads that change by the hour (TimedRoads.swift) are closed to a detour too, except where the route or a point already is.
        o.blocked.formUnion(timedBlocks(ends: Set((E + pointEdges).map { g.wayId($0) })).keys)

        var out = [Detour?](repeating: nil, count: points.count)
        var targetsF: [Int: [(ci: Int, frac: Double)]] = [:], targetsB = targetsF, searched: [Int] = []
        let routeIndex = Dictionary(E.enumerated().map { ($1, $0) }, uniquingKeysWith: { _, b in b })
        func snappedCoord(_ s: Snap) -> Coordinate { Coordinate(lat: (s.point.lat * 1e6).rounded() / 1e6, lon: (s.point.lon * 1e6).rounded() / 1e6) }
        for (i, sn) in snaps.enumerated() {
            guard let s = sn else { continue }
            // On the route: the snapped edge is a route edge at a travelled fraction, inside the window.
            if let k = routeIndex[s.edge] {
                let startT = k == 0 ? -ms(E[0], f0) : t[k], startA = k == 0 ? -len[0] * f0 : a[k]
                let pt = startT + ms(E[k], s.frac), pa = startA + len[k] * s.frac
                if pt >= t[ps] && pt <= t[pe] && pa >= a[ps] - 0.5 && pa <= a[pe] + 0.5 {
                    out[i] = Detour(index: i, detour_s: 0, detour_real_s: 0, leave_along_m: pa - a[ps], rejoin_along_m: pa - a[ps], snapped: snappedCoord(s),
                                    snap_distance_m: s.dist, on_route: true)
                    continue
                }
            }
            let twin = g.twin(s.edge)
            var f: [(Int, Double)] = [(s.edge, s.frac)], b: [(Int, Double)] = [(s.edge, 1 - s.frac)]
            if let tw = twin { f.append((tw, 1 - s.frac)); b.append((tw, s.frac)) }
            for (e, fr) in f where !o.blocked.contains(UInt32(e)) { targetsF[e, default: []].append((i, fr)) }
            for (e, fr) in b where !o.blocked.contains(UInt32(e)) { targetsB[e, default: []].append((i, fr)) }
            // A point within 1 m of a junction may be reached over, and left over, any edge there (as `compute` seeds its ends).
            let l = g.lengthM(s.edge)
            for v in [l * s.frac < 1 ? g.source(s.edge) : nil, l * (1 - s.frac) < 1 ? g.target(s.edge) : nil].compactMap({ $0 }) {
                for j in Int(g.revFirst[v])..<Int(g.revFirst[v + 1]) where !o.blocked.contains(g.revEdge[j]) { targetsF[Int(g.revEdge[j]), default: []].append((i, 1)) }
                for k in g.outEdges(v) where !o.blocked.contains(UInt32(k)) { targetsB[k, default: []].append((i, 1)) }
            }
            searched.append(i)
        }
        guard !searched.isEmpty else { return out }

        let useR = o.turnRestrictions && !g.restrPairs.isEmpty
        var fSeeds: [(state: Int, edge: Int, cost: Int64, real: Int64)] = [], bSeeds = fSeeds
        let edgeBased = o.turns != nil, nn = router.n  // edge-based states are n + e (SearchTurns.swift)
        func fSt(_ e: Int) -> Int { edgeBased ? nn + e : router.fState(e, useR) }
        func bSt(_ e: Int) -> Int { edgeBased ? nn + e : router.bState(e, useR) }
        for p in stride(from: max(ps, 1), through: min(pe, m - 1), by: 1) {
            fSeeds.append((fSt(E[p - 1]), E[p - 1], t[p] - t[ps], tr[p] - tr[ps]))
            bSeeds.append((bSt(E[p]), E[p], t[pe] - t[p] - turnAt(p), tr[pe] - tr[p] - turnAt(p)))  // the turn into E[p] is paid by the search
        }
        // The route's own start and end are points too (the driver can leave from where they are, or the trip can end at the stop's road):
        // as in `compute`, leave over the rest of the first edge's twin, and from the edge's end nodes when the point is on a junction.
        let startNodes = [len[0] * f0 < 1 ? g.source(E[0]) : nil, len[0] * (1 - f0) < 1 ? g.target(E[0]) : nil].compactMap { $0 }
        let endNodes = [len[m - 1] * fEnd < 1 ? g.source(E[m - 1]) : nil, len[m - 1] * (1 - fEnd) < 1 ? g.target(E[m - 1]) : nil].compactMap { $0 }
        if ps == 0 {
            if let tw = g.twin(E[0]) { fSeeds.append((fSt(tw), tw, ms(tw, f0), msReal(tw, f0))) }
            for v in startNodes { fSeeds.append((v, Int(NONE), 0, 0)) }
        }
        if pe == m {
            if let tw = g.twin(E[m - 1]) { bSeeds.append((bSt(tw), tw, ms(tw, 1 - fEnd), msReal(tw, 1 - fEnd))) }
            for v in endNodes { bSeeds.append((v, Int(NONE), 0, 0)) }
        }
        let budget = Int64(maxDetourS * 1000 * (clockOnly && o.searchCosts != nil ? 1.5 : 1))  // the preference can make a detour within the limit look longer
        let mark = UnsafeMutablePointer<Bool>.allocate(capacity: max(g.edgeCount, 1)); mark.initialize(repeating: false, count: max(g.edgeCount, 1))
        defer { mark.deallocate() }
        // Forward and backward arrays of the router are separate (df/pf, db/pb), so each pass cleans up after itself.
        let hf = try router.detourPass(forward: true, seeds: fSeeds, targets: targetsF, candidates: points.count, budgetMs: budget, real: realWts, o, tmark: mark)
        let hb = try router.detourPass(forward: false, seeds: bSeeds, targets: targetsB, candidates: points.count, budgetMs: budget, real: realWts, o, tmark: mark)
        // Route point of a seed edge: forward seed E[p-1] is point p, backward seed E[q] is point q; the start / end extras are points 0 / m.
        for i in searched {
            guard let s = snaps[i], hf[i].cost != INF, hb[i].cost != INF else { continue }
            let leave = routeIndex[hf[i].root].map { $0 + 1 } ?? 0, rejoin = routeIndex[hb[i].root] ?? m
            let d = hf[i].cost + hb[i].cost - total
            let clock = max(hf[i].real + hb[i].real - totalReal, 0)
            let sec = Double(clockOnly ? clock : max(d, 0)) / 1000
            guard sec <= maxDetourS else { continue }
            let real = clockOnly ? sec : Double(min(clock, d)) / 1000  // clock time can only be below the penalised cost
            out[i] = Detour(index: i, detour_s: sec, detour_real_s: sec <= 0 ? 0 : real, leave_along_m: a[leave] - a[ps], rejoin_along_m: a[rejoin] - a[ps], snapped: snappedCoord(s),
                            snap_distance_m: s.dist, on_route: d < 1)
        }
        return out
    }
}
