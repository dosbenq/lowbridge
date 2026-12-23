// Edge-based bidirectional Dijkstra with turn costs (LB-197), used when `SearchOptions.turns` is set.
//
// States: a node id u < n is "at u with no edge behind" (a point exactly on a junction: a node seed); n + e is, for the forward
// search, "arrived over edge e" (its label includes e) and, for the backward search, "about to leave over e" (its label
// includes e too). Relaxing edge k from forward state n + a costs turnMs(a, k) + w[k]; the backward search mirrors it. A
// forward state at node v and a backward state at v meet over the turn between them, so a route pays every turn exactly once
// and the usual stop rule (topF + topB >= mu) stays exact: this is Dijkstra on the edge-expanded graph. Turn restrictions are
// checked on every turn at a restricted junction exactly as in Search.swift (via-way bans walk the parent chain).
//
// Goal-directed (bidirectional A* with the average potential pf(v) = (piT(v) - piS(v)) / 2, Ikeda et al. 1994; Goldberg and
// Harrelson 2005): piX(v) is the straight-line distance from v to a fixed point near X divided by the fastest straight-line
// speed any edge allows (`IntersectionModel.vmax`), so every reduced cost w - pf(u) + pf(v) is >= 0 and the result is the same
// optimum as plain Dijkstra; keys are df + pf (forward) and db - pf (backward), and the stop rule topF + topB >= mu is unchanged
// (the potentials cancel). Edge-based states are about 2.3x the nodes on NC; the potentials win that back.
// The search with `turns == nil` (Search.swift) is untouched, so routes without the option do not change.
import Foundation

/// Heap entry with a real-valued key (label plus potential); 16 bytes. A stale entry is recognised by its key being above the
/// state's current label plus potential.
struct PEntry { var key: Double; var state: UInt32 }

/// 4-ary min-heap: half the levels of a binary heap, and the four children share a cache line.
struct PHeap {
    var a: [PEntry] = []
    var isEmpty: Bool { a.isEmpty }
    var topKey: Double { a[0].key }
    mutating func push(_ e: PEntry) {
        a.append(e)
        a.withUnsafeMutableBufferPointer { h in
            var i = h.count - 1
            while i > 0 { let p = (i - 1) >> 2; if h[p].key <= e.key { break }; h[i] = h[p]; i = p }
            h[i] = e
        }
    }
    mutating func pop() -> PEntry {
        let top = a[0], last = a.removeLast()
        a.withUnsafeMutableBufferPointer { h in
            let n = h.count
            guard n > 0 else { return }
            var i = 0
            while true {
                let c0 = 4 * i + 1
                if c0 >= n { break }
                var c = c0, ck = h[c0].key
                let end = min(c0 + 4, n)
                var j = c0 + 1
                while j < end { if h[j].key < ck { c = j; ck = h[j].key }; j += 1 }
                if ck >= last.key { break }
                h[i] = h[c]; i = c
            }
            h[i] = last
        }
        return top
    }
}

extension Router {
    /// Allocate the edge-based label buffers now (`Engine.prepare()`), instead of on the first search.
    func reserve() { ensureCapacity(n + g.edgeCount) }

    /// Grow the label buffers to `s` states (all reset: every search leaves them at INF / NONE). The edge-based search keeps no
    /// edge buffers (`pfE`, `pbE`): the edge of state n + e is e, so they stay at the node-based size (saves 8 bytes a state).
    func ensureCapacity(_ s: Int) {
        guard s > capacity else { return }
        [df, db].forEach { $0.deallocate() }; [pfS, pbS].forEach { $0.deallocate() }
        func buf<T>(_ v: T, _ c: Int) -> UnsafeMutablePointer<T> { let p = UnsafeMutablePointer<T>.allocate(capacity: c); p.initialize(repeating: v, count: c); return p }
        df = buf(INF, s); db = buf(INF, s)
        pfS = buf(NONE, s); pbS = buf(NONE, s)
        capacity = s
        if fAt == nil { fAt = buf(false, n); bAt = buf(false, n); pot = buf(Double.nan, n) }
    }

    func searchTurns(fwd: [(Int, UInt32, Int64)], bwd: [(Int, UInt32, Int64)], _ o: SearchOptions, _ T: IntersectionModel) -> SearchResult? {
        let n = n, hgv = o.hgv, useR = o.turnRestrictions && !g.restrPairs.isEmpty
        let useSkip = !o.blocked.isEmpty, cancel = o.cancel, polling = o.cancel != nil
        if cancel?.isCancelled == true { return nil }
        ensureCapacity(n + g.edgeCount)
        edgeStates = true
        let sc = o.searchCosts ?? o.costs, wts = sc?.wt ?? g.wt, rws = sc?.revW ?? g.revW
        for e in o.blocked { skip[Int(e)] = true }
        for r in o.inactiveRestrictions { inactive[r] = true }
        var hf = PHeap(), hb = PHeap(), touched: [UInt32] = [], nodes: [UInt32] = []
        swap(&touched, &self.touched)
        hf.a.reserveCapacity(1024); hb.a.reserveCapacity(1024)
        // Potentials: fixed points at the first forward and backward seed, scaled by the fastest straight-line speed.
        let inv = 1 / T.vmax(o.bound ?? o.costs), P = T.proj
        let sNode = fwd.first.map { $0.0 < n ? $0.0 : Int(g.tgt[$0.0 - n]) } ?? 0
        let tNode = bwd.first.map { $0.0 < n ? $0.0 : Int(g.src[$0.0 - n]) } ?? 0
        let (sx, sy) = P.xy(sNode), (tx, ty) = P.xy(tNode)
        let df = df, db = db, pfS = pfS, pbS = pbS, skip = skip, fAt = fAt!, bAt = bAt!, pot = pot!
        /// Potential of node v, memoised per search (reset with fAt / bAt: callers mark the node first).
        @inline(__always) func pf(_ v: Int) -> Double {
            let m = pot[v]
            if !m.isNaN { return m }
            let (x, y) = P.xy(v)
            let r = (((x - tx) * (x - tx) + (y - ty) * (y - ty)).squareRoot() - ((x - sx) * (x - sx) + (y - sy) * (y - sy)).squareRoot()) * inv * 0.5
            pot[v] = r
            return r
        }
        let restricted = g.restricted, popped = popped
        var aborted = false
        var mu = INF, meet = (f: -1, b: -1, fS: NONE, fE: NONE, bS: NONE, bE: NONE), settled = 0
        /// The edge a state stands for: n + e is edge e, a node state has none.
        @inline(__always) func eOf(_ s: Int) -> UInt32 { s >= n ? UInt32(s - n) : NONE }
        @inline(__always) func cand(_ c: Int64, _ x: Int, _ y: Int) {
            if c < mu { mu = c; meet = (x, y, pfS[x], eOf(x), pbS[y], eOf(y)) }
        }
        @inline(__always) func mark(_ x: Int) { if df[x] == INF && db[x] == INF { touched.append(UInt32(x)) } }
        @inline(__always) func atNode(_ v: Int, _ flags: UnsafeMutablePointer<Bool>) {
            if !fAt[v] && !bAt[v] { nodes.append(UInt32(v)) }
            flags[v] = true
        }
        /// Forward state x (at node v, label c) against every backward state at v.
        func meetF(_ x: Int, _ v: Int, _ c: Int64) {
            guard bAt[v] else { return }
            if db[v] != INF { cand(c + db[v], x, v) }  // the destination is the node itself
            for b in g.outEdges(v) {
                let y = n + b
                guard db[y] != INF else { continue }
                if x >= n {
                    let a = x - n
                    if useR && restricted[v] && banned(a, b, x, y, hgv) { continue }
                    let t = T.turnMs(a, b)
                    if t >= 0 { cand(c + t + db[y], x, y) }
                } else { cand(c + db[y], x, y) }
            }
        }
        /// Backward state y (at node u, label c) against every forward state at u.
        func meetB(_ y: Int, _ u: Int, _ c: Int64) {
            guard fAt[u] else { return }
            if df[u] != INF { cand(df[u] + c, u, y) }
            for j in Int(g.revFirst[u])..<Int(g.revFirst[u + 1]) {
                let a = Int(g.revEdge[j]), x = n + a
                guard df[x] != INF else { continue }
                if y >= n {
                    let b = y - n
                    if useR && restricted[u] && banned(a, b, x, y, hgv) { continue }
                    let t = T.turnMs(a, b)
                    if t >= 0 { cand(df[x] + t + c, x, y) }
                } else { cand(df[x] + c, x, y) }
            }
        }
        @inline(__always) func fNode(_ x: Int) -> Int { x < n ? x : Int(g.tgt[x - n]) }
        @inline(__always) func bNode(_ y: Int) -> Int { y < n ? y : Int(g.src[y - n]) }
        for (x, e, c) in fwd where c < df[x] && (e == NONE || !useSkip || !skip[Int(e)]) {
            mark(x); df[x] = c; atNode(fNode(x), fAt); hf.push(PEntry(key: Double(c) + pf(fNode(x)), state: UInt32(x)))
        }
        for (y, e, c) in bwd where c < db[y] && (e == NONE || !useSkip || !skip[Int(e)]) {
            mark(y); db[y] = c; atNode(bNode(y), bAt); hb.push(PEntry(key: Double(c) - pf(bNode(y)), state: UInt32(y)))
        }
        for (x, _, _) in fwd where df[x] != INF { meetF(x, fNode(x), df[x]) }
        g.fwdFirst.withUnsafeBufferPointer { ff in g.tgt.withUnsafeBufferPointer { tg in
        wts.withUnsafeBufferPointer { w in g.revFirst.withUnsafeBufferPointer { rf in
        g.revSrc.withUnsafeBufferPointer { rs in rws.withUnsafeBufferPointer { rw in
        g.revEdge.withUnsafeBufferPointer { re in g.restricted.withUnsafeBufferPointer { isR in
        g.src.withUnsafeBufferPointer { sr in
            let turn = T.fn(src: sr.baseAddress!, tgt: tg.baseAddress!)
            while !hf.isEmpty && !hb.isEmpty {
                let kf = hf.topKey, kb = hb.topKey
                if kf + kb >= Double(mu) { break }
                if kf <= kb {
                    let top = hf.pop(); let x = Int(top.state), d = df[x]
                    if top.key > Double(d) + pot[fNode(x)] + 0.5 { continue }  // stale: the state was relabelled lower since
                    settled += 1
                    if polling && settled & (CancelToken.pollEvery - 1) == 0 && cancel!.isCancelled { aborted = true; break }
                    let a = x >= n ? x - n : -1
                    let v = a >= 0 ? Int(tg[a]) : x
                    if let p = popped { p[v] = 1 }
                    let checkBan = a >= 0 && useR && isR[v]
                    for k in Int(ff[v])..<Int(ff[v + 1]) {
                        if useSkip && skip[k] { continue }
                        if checkBan && banned(a, k, x, nil, hgv) { continue }
                        let y = n + k
                        let tc = a >= 0 ? turn(a, k) : 0
                        if tc < 0 { continue }
                        let nd = d + tc + Int64(w[k])
                        if nd < df[y] {
                            if df[y] == INF && db[y] == INF { touched.append(UInt32(y)) }
                            df[y] = nd; pfS[y] = UInt32(x)
                            let t = Int(tg[k])
                            if !fAt[t] { atNode(t, fAt) }
                            hf.push(PEntry(key: Double(nd) + pf(t), state: UInt32(y)))
                            meetF(y, t, nd)
                        }
                    }
                } else {
                    let top = hb.pop(); let y = Int(top.state), d = db[y]
                    if top.key > Double(d) - pot[bNode(y)] + 0.5 { continue }
                    settled += 1
                    if polling && settled & (CancelToken.pollEvery - 1) == 0 && cancel!.isCancelled { aborted = true; break }
                    let b = y >= n ? y - n : -1
                    let u = b >= 0 ? Int(sr[b]) : y
                    if let p = popped { p[u] = 1 }
                    let checkBan = b >= 0 && useR && isR[u]
                    for j in Int(rf[u])..<Int(rf[u + 1]) {
                        let p = Int(re[j])
                        if useSkip && skip[p] { continue }
                        if checkBan && banned(p, b, nil, y, hgv) { continue }
                        let x = n + p
                        let tc = b >= 0 ? turn(p, b) : 0
                        if tc < 0 { continue }
                        let nd = d + tc + Int64(rw[j])
                        if nd < db[x] {
                            if df[x] == INF && db[x] == INF { touched.append(UInt32(x)) }
                            db[x] = nd; pbS[x] = UInt32(y)
                            let z = Int(rs[j])
                            if !bAt[z] { atNode(z, bAt) }
                            hb.push(PEntry(key: Double(nd) - pf(z), state: UInt32(x)))
                            meetB(x, z, nd)
                        }
                    }
                }
            }
        }}}}}}}}}
        defer {
            edgeStates = false
            for s in touched { let i = Int(s); df[i] = INF; db[i] = INF; pfS[i] = NONE; pbS[i] = NONE }
            for v in nodes { fAt[Int(v)] = false; bAt[Int(v)] = false; pot[Int(v)] = .nan }
            touched.removeAll(keepingCapacity: true)
            swap(&touched, &self.touched)
            for e in o.blocked { skip[Int(e)] = false }
            for r in o.inactiveRestrictions { inactive[r] = false }
        }
        guard meet.f >= 0, !aborted else { return nil }
        var path: [Int] = []
        var e = meet.fE, x = meet.fS
        while e != NONE { path.append(Int(e)); if x == NONE { break }; e = eOf(Int(x)); x = pfS[Int(x)] }
        path.reverse()
        e = meet.bE; x = meet.bS
        while e != NONE { path.append(Int(e)); if x == NONE { break }; e = eOf(Int(x)); x = pbS[Int(x)] }
        return SearchResult(costMs: mu, edges: path, settled: settled)
    }
}
