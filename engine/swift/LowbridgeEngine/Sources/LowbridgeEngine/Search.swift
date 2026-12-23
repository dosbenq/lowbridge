// Bidirectional Dijkstra with one-ways (by construction of the graph) and turn restrictions.
//
// Hybrid state space: one state per node, except at restricted junctions (graph.restricted),
// where the forward search keeps one state per incoming edge and the backward search one state
// per outgoing edge, so bans can be checked on the turn. With restrictions off (or a graph
// without them) this is exactly the LB-003 node-based search: same algorithm, same stop rule
// (topF + topB >= mu). Via-node bans are exact. Via-way bans also check the parent chain; a
// label is path independent, so they can make a route longer than optimal but never illegal.
// U-turns are allowed unless a restriction bans them (OSM no_u_turn / only_* relations).
//
// Forward label of a state = cost from the origin to its node; backward label = cost from
// its node to the destination. pfE/pbE: the edge into / out of the state's node on its path.

public struct SearchOptions {
    public var turnRestrictions = true, hgv = false
    public var costs: EdgeCosts? = nil  // nil: graph weight_ms (speed limits)
    /// The travel times the route is chosen by, when they are not the ones reported (`costs`): heavy trucks (TurnCosts.swift, `truckChoice`). nil: `costs`.
    var choice: EdgeCosts? = nil
    /// The table whose fastest edge bounds the turn search's potentials (`choice` or `costs` before live traffic, which only slows). nil: `costs`.
    var bound: EdgeCosts? = nil
    public var searchCosts: EdgeCosts? = nil  // when set, the weights the search minimises (costs + avoid penalties, Avoid.swift)
    /// Vehicle filter (VehicleFilter.swift): edges closed to the vehicle, turn restrictions that do not apply.
    public var blocked = Set<UInt32>(), inactiveRestrictions = Set<Int>()
    public var cancel: CancelToken? = nil  // polled in the search loop; a cancelled search returns nil (#155)
    /// Turn and intersection costs (TurnCosts.swift): when set the search is edge-based everywhere and pays `turns.turnMs` on
    /// every turn (SearchTurns.swift); `costs` should then hold the model's edge weights. nil: the search below, unchanged.
    public var turns: IntersectionModel? = nil
    public init() {}
}

public struct SearchResult { public var costMs: Int64; public var edges: [Int]; public var settled: Int }

struct Entry { var key: Int64; var state: UInt32 }

struct MinHeap {
    var a: [Entry] = []
    var isEmpty: Bool { a.isEmpty }
    var topKey: Int64 { a[0].key }
    mutating func push(_ e: Entry) {
        a.append(e)
        var i = a.count - 1
        while i > 0 { let p = (i - 1) >> 1; if a[p].key <= e.key { break }; a[i] = a[p]; i = p }
        a[i] = e
    }
    mutating func pop() -> Entry {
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

// Int64 keys: avoid (10x), start-heading (6 h) and alternative penalties inflate costs; an Int32 would overflow at ~596 h (#102).
let INF = Int64.max

/// Reusable search state for one graph (not thread safe; use one per thread).
public final class Router {
    public let g: Graph
    let n: Int
    // Raw buffers: no bounds checks or copy-on-write in the hot loop.
    // Sized n + slotCount; grown to n + edgeCount on the first edge-based search (SearchTurns.swift).
    var df, db: UnsafeMutablePointer<Int64>
    var pfS, pfE, pbS, pbE: UnsafeMutablePointer<UInt32>
    var capacity: Int
    var fAt: UnsafeMutablePointer<Bool>? = nil, bAt: UnsafeMutablePointer<Bool>? = nil  // edge-based search: a node has a forward / backward label
    var pot: UnsafeMutablePointer<Double>? = nil  // edge-based search: memoised node potentials (NaN: not computed)
    let skip, inactive: UnsafeMutablePointer<Bool>  // closed edges; turn restrictions that do not apply (VehicleFilter)
    var touched: [UInt32] = []
    /// Set while the edge-based search (SearchTurns.swift) runs: a state n + e stands for edge e and `pfE` / `pbE` hold nothing for it.
    var edgeStates = false
    var hf = MinHeap(), hb = MinHeap()
    /// WW-7: when set (one byte per node, owned by the caller), a search writes 1 at every node it pops, from either end. The cell
    /// router reads it to fetch the neighbours behind the border edges the search reached. nil: nothing is recorded.
    var popped: UnsafeMutablePointer<UInt8>? = nil

    public init(graph: Graph) {
        g = graph; n = graph.nodeCount
        let s = n + graph.slotCount, m = max(graph.edgeCount, 1)
        func buf<T>(_ v: T, _ c: Int) -> UnsafeMutablePointer<T> { let p = UnsafeMutablePointer<T>.allocate(capacity: c); p.initialize(repeating: v, count: c); return p }
        capacity = s
        df = buf(INF, s); db = buf(INF, s)
        pfS = buf(NONE, s); pfE = buf(NONE, s); pbS = buf(NONE, s); pbE = buf(NONE, s)
        skip = buf(false, m); inactive = buf(false, max(graph.restrictionStats.total, 1))
    }
    deinit {
        [df, db].forEach { $0.deallocate() }; [pfS, pfE, pbS, pbE].forEach { $0.deallocate() }; skip.deallocate(); inactive.deallocate()
        fAt?.deallocate(); bAt?.deallocate(); pot?.deallocate()
    }

    /// Forward state for arriving over edge e; backward state for leaving over edge e.
    @inline(__always) func fState(_ e: Int, _ r: Bool) -> Int { r && g.restricted[Int(g.tgt[e])] ? n + Int(g.inSlot[e]) : Int(g.tgt[e]) }
    @inline(__always) func bState(_ e: Int, _ r: Bool) -> Int { r && g.restricted[Int(g.src[e])] ? n + Int(g.outSlot[e]) : Int(g.src[e]) }

    /// Node-to-node search (benchmarks and the agreement check).
    public func route(from s: Int, to t: Int, _ o: SearchOptions = .init()) -> SearchResult? {
        if let tm = o.turns { return searchTurns(fwd: [(s, NONE, 0)], bwd: [(t, NONE, 0)], o, tm) }
        return search(fwd: [(s, NONE, 0)], bwd: [(t, NONE, 0)], o)
    }

    /// Edge seeds: forward (edge, cost to reach its end), backward (edge, cost from its start).
    /// Nodes seed with cost 0 (a point exactly on a junction).
    public func search(fromEdges f: [(Int, Int64)], toEdges b: [(Int, Int64)], fromNodes fn: [Int] = [], toNodes tn: [Int] = [],
                       _ o: SearchOptions) -> SearchResult? {
        if let t = o.turns {  // edge-based: state n + e for every edge
            return searchTurns(fwd: f.map { (n + $0.0, UInt32($0.0), $0.1) } + fn.map { ($0, NONE, 0) },
                               bwd: b.map { (n + $0.0, UInt32($0.0), $0.1) } + tn.map { ($0, NONE, 0) }, o, t)
        }
        return search(fwd: f.map { (fState($0.0, o.turnRestrictions), UInt32($0.0), $0.1) } + fn.map { ($0, NONE, 0) },
               bwd: b.map { (bState($0.0, o.turnRestrictions), UInt32($0.0), $0.1) } + tn.map { ($0, NONE, 0) }, o)
    }

    func search(fwd: [(Int, UInt32, Int64)], bwd: [(Int, UInt32, Int64)], _ o: SearchOptions) -> SearchResult? {
        let n = n, hgv = o.hgv, useR = o.turnRestrictions && !g.restrPairs.isEmpty
        let useSkip = !o.blocked.isEmpty, cancel = o.cancel, polling = o.cancel != nil
        if cancel?.isCancelled == true { return nil }
        let sc = o.searchCosts ?? o.costs, wts = sc?.wt ?? g.wt, rws = sc?.revW ?? g.revW  // the one cost hook
        for e in o.blocked { skip[Int(e)] = true }
        for r in o.inactiveRestrictions { inactive[r] = true }
        var hf = MinHeap(), hb = MinHeap(), touched: [UInt32] = []
        swap(&hf, &self.hf); swap(&hb, &self.hb); swap(&touched, &self.touched)
        let df = df, db = db, pfS = pfS, pfE = pfE, pbS = pbS, pbE = pbE, skip = skip, popped = popped
        // Best meeting: forward state, backward state, and their parent links at that moment
        // (labels may improve later through another parent).
        var aborted = false
        var mu = INF, meet = (f: -1, b: -1, fS: NONE, fE: NONE, bS: NONE, bE: NONE), settled = 0
        @inline(__always) func cand(_ c: Int64, _ x: Int, _ y: Int) {
            if c < mu { mu = c; meet = (x, y, pfS[x], pfE[x], pbS[y], pbE[y]) }
        }
        @inline(__always) func mark(_ x: Int) { if df[x] == INF && db[x] == INF { touched.append(UInt32(x)) } }
        /// Meeting checks at restricted node v after forward state x (cost c) is labelled.
        func meetF(_ x: Int, _ v: Int, _ c: Int64) {
            if db[v] != INF { cand(c + db[v], x, v) }  // backward seed on the node itself
            for b in g.outEdges(v) {
                let y = n + Int(g.outSlot[b])
                if db[y] != INF && (x < n || !banned(Int(pfE[x]), b, x, y, hgv)) { cand(c + db[y], x, y) }
            }
        }
        func meetB(_ y: Int, _ u: Int, _ c: Int64) {
            if df[u] != INF { cand(df[u] + c, u, y) }
            for j in Int(g.revFirst[u])..<Int(g.revFirst[u + 1]) {
                let a = Int(g.revEdge[j]), x = n + Int(g.inSlot[a])
                if df[x] != INF && (y < n || !banned(a, Int(pbE[y]), x, y, hgv)) { cand(df[x] + c, x, y) }
            }
        }
        for (x, e, c) in fwd where c < df[x] && (e == NONE || !useSkip || !skip[Int(e)]) {
            mark(x); df[x] = c; pfE[x] = e; hf.push(Entry(key: c, state: UInt32(x)))
        }
        for (y, e, c) in bwd where c < db[y] && (e == NONE || !useSkip || !skip[Int(e)]) {
            mark(y); db[y] = c; pbE[y] = e; hb.push(Entry(key: c, state: UInt32(y)))
        }
        for (x, e, _) in fwd where df[x] != INF {
            if useR && (x >= n || g.restricted[x]) { meetF(x, x < n ? x : Int(g.tgt[Int(e)]), df[x]) }
            else if db[x] != INF { cand(df[x] + db[x], x, x) }
        }
        g.fwdFirst.withUnsafeBufferPointer { ff in g.tgt.withUnsafeBufferPointer { tg in
        wts.withUnsafeBufferPointer { w in g.revFirst.withUnsafeBufferPointer { rf in
        g.revSrc.withUnsafeBufferPointer { rs in rws.withUnsafeBufferPointer { rw in
        g.revEdge.withUnsafeBufferPointer { re in g.restricted.withUnsafeBufferPointer { isR in
        g.inSlot.withUnsafeBufferPointer { inS in g.outSlot.withUnsafeBufferPointer { outS in
            while !hf.isEmpty && !hb.isEmpty {
                let kf = hf.topKey, kb = hb.topKey
                if kf + kb >= mu { break }
                if kf <= kb {
                    let top = hf.pop(); let x = Int(top.state), d = top.key
                    if d > df[x] { continue }
                    settled += 1
                    if polling && settled & (CancelToken.pollEvery - 1) == 0 && cancel!.isCancelled { aborted = true; break }  // leave through the cleanup below
                    let slot = x >= n, a = Int(pfE[x])
                    let v = slot ? Int(tg[a]) : x
                    if let p = popped { p[v] = 1 }
                    for k in Int(ff[v])..<Int(ff[v + 1]) {
                        if useSkip && skip[k] { continue }
                        if slot && banned(a, k, x, nil, hgv) { continue }
                        let t = Int(tg[k]), r = useR && isR[t]
                        let y = r ? n + Int(inS[k]) : t
                        let nd = d + Int64(w[k])
                        if nd < df[y] {
                            if df[y] == INF && db[y] == INF { touched.append(UInt32(y)) }
                            df[y] = nd; pfS[y] = UInt32(x); pfE[y] = UInt32(k)
                            hf.push(Entry(key: nd, state: UInt32(y)))
                            if r { meetF(y, t, nd) } else if db[y] != INF { cand(nd + db[y], y, y) }
                        }
                    }
                } else {
                    let top = hb.pop(); let y = Int(top.state), d = top.key
                    if d > db[y] { continue }
                    settled += 1
                    if polling && settled & (CancelToken.pollEvery - 1) == 0 && cancel!.isCancelled { aborted = true; break }
                    let slot = y >= n, b = Int(pbE[y])
                    let u = slot ? Int(g.src[b]) : y
                    if let p = popped { p[u] = 1 }
                    for j in Int(rf[u])..<Int(rf[u + 1]) {
                        let p = Int(re[j])
                        if useSkip && skip[p] { continue }
                        if slot && banned(p, b, nil, y, hgv) { continue }
                        let z = Int(rs[j]), r = useR && isR[z]
                        let x = r ? n + Int(outS[p]) : z
                        let nd = d + Int64(rw[j])
                        if nd < db[x] {
                            if df[x] == INF && db[x] == INF { touched.append(UInt32(x)) }
                            db[x] = nd; pbS[x] = UInt32(y); pbE[x] = UInt32(p)
                            hb.push(Entry(key: nd, state: UInt32(x)))
                            if r { meetB(x, z, nd) } else if df[x] != INF { cand(df[x] + nd, x, x) }
                        }
                    }
                }
            }
        }}}}}}}}}}
        defer {
            for s in touched { let i = Int(s); df[i] = INF; db[i] = INF; pfS[i] = NONE; pfE[i] = NONE; pbS[i] = NONE; pbE[i] = NONE }
            touched.removeAll(keepingCapacity: true)
            hf.a.removeAll(keepingCapacity: true); hb.a.removeAll(keepingCapacity: true)
            swap(&hf, &self.hf); swap(&hb, &self.hb); swap(&touched, &self.touched)
            for e in o.blocked { skip[Int(e)] = false }
            for r in o.inactiveRestrictions { inactive[r] = false }
        }
        guard meet.f >= 0, !aborted else { return nil }
        var path: [Int] = []
        var e = meet.fE, x = meet.fS
        while e != NONE { path.append(Int(e)); if x == NONE { break }; e = pfE[Int(x)]; x = pfS[Int(x)] }
        path.reverse()
        e = meet.bE; x = meet.bS
        while e != NONE { path.append(Int(e)); if x == NONE { break }; e = pbE[Int(x)]; x = pbS[Int(x)] }
        return SearchResult(costMs: mu, edges: path, settled: settled)
    }

    /// Is the turn a->b banned? `x`: forward state reached over a (walk its parents back);
    /// `y`: backward state leaving over b (walk forward). A restriction bans only when its whole
    /// edge sequence is matched; a side that is not given cannot be matched.
    func banned(_ a: Int, _ b: Int, _ x: Int?, _ y: Int?, _ hgv: Bool) -> Bool {
        guard let list = g.restrPairs[UInt64(a) << 32 | UInt64(b)] else { return false }
        outer: for (r, i) in list {
            let (seq, hgvOnly) = g.restriction(r)
            if (hgvOnly && !hgv) || inactive[r] { continue }
            var s = x.map(UInt32.init) ?? NONE
            for j in stride(from: i - 1, through: 0, by: -1) {
                guard s != NONE else { continue outer }
                s = pfS[Int(s)]
                guard s != NONE, (edgeStates ? (s >= UInt32(n) ? s - UInt32(n) : NONE) : pfE[Int(s)]) == seq[j] else { continue outer }
            }
            s = y.map(UInt32.init) ?? NONE
            for j in (i + 2)..<max(i + 2, seq.count) {
                guard s != NONE else { continue outer }
                s = pbS[Int(s)]
                guard s != NONE, (edgeStates ? (s >= UInt32(n) ? s - UInt32(n) : NONE) : pbE[Int(s)]) == seq[j] else { continue outer }
            }
            return true
        }
        return false
    }
}
