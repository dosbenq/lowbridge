// Which roads of the loaded cells can be on a route at least as fast as one already found (docs/interfaces/graph_cells.md, "Long trips").
//
// The engine never charges a road less than its `SearchFloor`: `weight_ms` times the least factor of its class, with the signals and signed stops, avoided roads and
// minor-road preference that are sure to count; the rest (urban factor, other junction delays, turns) only adds. So with `from` the least sum of
// weights from the start and `to` the least sum to the end, over every road of the loaded cells, a road with from + weight + to above the time of the
// route found is on no faster route. The graph here holds times only (about 16 bytes a road), so it can take every road where the engine's cannot.
import Foundation

/// Min-heap of (time in ms, node) packed into one word.
struct WordHeap {
    var a: [UInt64] = []
    var isEmpty: Bool { a.isEmpty }
    mutating func push(_ time: UInt64, _ node: Int) {
        let x = time << 32 | UInt64(node)
        a.append(x)
        a.withUnsafeMutableBufferPointer { h in
            var i = h.count - 1
            while i > 0 { let p = (i - 1) >> 1; if h[p] <= x { break }; h[i] = h[p]; i = p }
            h[i] = x
        }
    }
    mutating func pop() -> (time: UInt64, node: Int) {
        let top = a[0], x = a.removeLast()
        a.withUnsafeMutableBufferPointer { h in
            let n = h.count
            guard n > 0 else { return }
            var i = 0
            while true { var c = 2 * i + 1; if c >= n { break }; if c + 1 < n && h[c + 1] < h[c] { c += 1 }; if h[c] >= x { break }; h[i] = h[c]; i = c }
            h[i] = x
        }
        return (top >> 32, Int(top & 0xFFFF_FFFF))
    }
}

/// Every road of some cells as times between nodes.
struct BoundGraph {
    /// Faster than any road, in a straight line (km/h): 85 mph is the highest limit in the US, and motorways outside towns count 3 % faster than the limit.
    static let vmaxKmh = 145.0
    /// How much sooner than the known roads (whose turns are not counted here) a way through an unloaded cell has to be able to arrive.
    static let slackMs: UInt64 = 10_000
    /// Local roads (below the highway level) in a straight line: all that an unloaded cell can add, since its highways are in the `hw` cells. An assumption, not a
    /// bound: a straight 65 mph secondary road is faster. Checked on the trips in results/nav/NAV-1.md.
    static let localKmh = 90.0

    let cells: [(key: CellTile, local: Bool, nodes: Range<Int>, edges: Range<Int>)]
    let latlon: [Int32], first: [UInt32], tgt: [UInt32], w: [UInt32], revFirst: [UInt32], revEdge: [UInt32], src: [UInt32]
    /// Nodes with a road into a local cell that is not loaded.
    let frontier: [(node: Int, tile: CellTile)]

    /// `avoid`: roads the request would rather not use cost what the search charges for them (Avoid.swift).
    /// `floor`: the least the search of this request charges for a road.
    /// `towns`: the squares known to be towns, also where the side streets are not loaded.
    init(_ files: [CellFile], avoid: Avoid, floor: SearchFloor, towns: TownSquares? = nil) throws {
        let towns = towns.flatMap { $0.density >= floor.urbanJunctionsPerKm2 ? $0 : nil }  // made for this rule or a stricter one
        let ordered = files.filter { $0.level == "local" } + files.filter { $0.level != "local" }
        let nLocal = ordered.filter { $0.level == "local" }.count
        // keys that another cell can name: border targets, and every node of the highway cells
        var id: [UInt64: UInt32] = [:]
        for (i, c) in ordered.enumerated() {
            for k in try c.array("b_osm", as: UInt64.self) { id[k] = NONE }
            if i >= nLocal { for k in try c.array("n_osm", as: UInt64.self) { id[k] = NONE } }
        }
        var cells: [(CellTile, Bool, Range<Int>, Range<Int>)] = [], ll: [Int32] = [], first: [UInt32] = [], ghost: [Bool] = [], frontier: [(Int, CellTile)] = []
        let n = ordered.reduce(0) { $0 + $1.nodeCount }, m = ordered.reduce(0) { $0 + $1.edgeCount }
        ll.reserveCapacity(2 * n); first.reserveCapacity(n + 1); ghost.reserveCapacity(n)
        var tgt = [UInt32](repeating: NONE, count: m), w = tgt
        let loaded = Set(ordered[..<nLocal].map { CellTile($0.x, $0.y) })
        var nodeAt = 0, edgeAt = 0
        for (i, c) in ordered.enumerated() {
            let keys = try c.array("n_osm", as: UInt64.self), fo = try c.array("first_out", as: UInt32.self), tw = try c.array("e_w", as: UInt32.self), et = try c.array("e_tgt", as: UInt32.self)
            guard fo.count == keys.count + 1, tw.count == et.count, Int(fo.last ?? 0) == et.count else { throw CellError.corrupt("array lengths of \(c.level)/\(c.x)/\(c.y)") }
            ll.append(contentsOf: try c.array("n_latlon", as: Int32.self))
            for u in 0..<keys.count {
                first.append(UInt32(edgeAt) + fo[u])
                // a highway node that lies in a loaded local cell is that cell's node, and its highway edges are that cell's edges
                if let had = id[keys[u]] { if had == NONE { id[keys[u]] = UInt32(nodeAt + u); ghost.append(false) } else { ghost.append(true) } } else { ghost.append(false) }
            }
            for j in 0..<et.count {
                if et[j] != NONE { tgt[edgeAt + j] = UInt32(nodeAt) + et[j] }
            }
            if i < nLocal {
                let be = try c.array("b_edge", as: UInt32.self), bc = try c.array("b_cell", as: UInt32.self)
                var u = 0
                for (k, e) in be.enumerated() {
                    while Int(fo[u + 1]) <= Int(e) { u += 1 }
                    let t = CellTile(Int(bc[k] >> 16), Int(bc[k] & 0xFFFF))
                    if !loaded.contains(t) { frontier.append((nodeAt + u, t)) }
                }
            }
            cells.append((CellTile(c.x, c.y), i < nLocal, nodeAt..<(nodeAt + keys.count), edgeAt..<(edgeAt + et.count)))
            nodeAt += keys.count; edgeAt += et.count
        }
        first.append(UInt32(m))
        for (i, c) in ordered.enumerated() {
            let be = try c.array("b_edge", as: UInt32.self), bo = try c.array("b_osm", as: UInt64.self), at = cells[i].3.lowerBound
            for (k, e) in be.enumerated() { if let t = id[bo[k]] { tgt[at + Int(e)] = t } }
            // edges into a highway node that is a local cell's node lead to that node
            if i >= nLocal {
                let keys = try c.array("n_osm", as: UInt64.self), from = cells[i].2.lowerBound
                for j in cells[i].3 where tgt[j] != NONE && Int(tgt[j]) >= from && Int(tgt[j]) < from + keys.count && ghost[Int(tgt[j])] { tgt[j] = id[keys[Int(tgt[j]) - from]]! }
            }
        }
        id = [:]
        var src = [UInt32](repeating: 0, count: m), rf = [UInt32](repeating: 0, count: n + 1), re = src
        for u in 0..<n { for e in Int(first[u])..<Int(first[u + 1]) { src[e] = UInt32(u); if ghost[u] { tgt[e] = NONE }; if tgt[e] != NONE { rf[Int(tgt[e]) + 1] += 1 } } }
        for i in 0..<n { rf[i + 1] += rf[i] }
        var fill = rf
        for e in 0..<m where tgt[e] != NONE { let t = Int(tgt[e]); re[Int(fill[t])] = UInt32(e); fill[t] += 1 }
        // Town or country as `IntersectionModel` tells them apart: junctions per km2 in a 0.01 degree cell. Junctions of cells that are not loaded are missing, which only
        // makes a town look like country, the faster of the two.
        var junctions: [Int64: Int] = [:]
        func grid(_ u: Int) -> Int64 { IntersectionModel.densityCell((Double(ll[2 * u]) * 1e-7, Double(ll[2 * u + 1]) * 1e-7)) }
        if floor.hasTowns {
            var nb: [UInt32] = []
            for u in 0..<n where !ghost[u] {
                nb.removeAll(keepingCapacity: true)
                for e in Int(first[u])..<Int(first[u + 1]) where tgt[e] != NONE && !nb.contains(tgt[e]) { nb.append(tgt[e]) }
                for i in Int(rf[u])..<Int(rf[u + 1]) { let v = src[Int(re[i])]; if !nb.contains(v) { nb.append(v) } }
                if nb.count >= 3 { junctions[grid(u), default: 0] += 1 }
            }
        }
        for (i, c) in ordered.enumerated() {
            let tw = try c.array("e_w", as: UInt32.self), ef = try c.array("e_flags", as: UInt16.self), rc = try c.array("e_rc", as: UInt8.self), len = try c.array("e_len", as: UInt32.self)
            guard ef.count == tw.count, rc.count == tw.count, len.count == tw.count else { throw CellError.corrupt("array lengths of \(c.level)/\(c.x)/\(c.y)") }
            let at = cells[i].3.lowerBound
            for u in cells[i].2 {
                let km2 = 1.1132 * cos(Double(ll[2 * u]) * 1e-7 * .pi / 180) * 1.1057
                let sq = grid(u), town = floor.hasTowns && (towns?.squares.contains(sq) == true || Double(junctions[sq] ?? 0) / km2 >= floor.urbanJunctionsPerKm2)
                for e in Int(first[u])..<Int(first[u + 1]) { w[e] = floor.weight(tw[e - at], roadClass: rc[e - at], flags: ef[e - at], town: town) }
            }
            if floor.signalMs > 0 || floor.stopMs > 0 || floor.giveWayMs > 0 {
                // only what `IntersectionModel` is sure to charge: a signal on a road of 30 m or more, a stop or give-way sign that names its direction
                let feat = try c.bytes("feat")
                let signal = floor.signalMs, stop = floor.stopMs, give = floor.giveWayMs
                var last = (edge: -1, signal: false, stop: UInt32(0))
                for r in 0..<(feat.count / 12) {
                    let e = feat.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 12 * r, as: UInt32.self)) }, type = feat[12 * r + 10], dir = feat[12 * r + 11]
                    guard e < tw.count else { throw CellError.corrupt("feature edge") }
                    if e != last.edge { last = (e, false, 0) }  // rows are sorted by road
                    if type == 3 && !last.signal && len[e] >= 300 { last.signal = true; w[at + e] += signal }
                    if (type == 1 || type == 2) && dir != 0 { let s = type == 1 ? stop : give; if s > last.stop { w[at + e] += s - last.stop; last.stop = s } }
                }
            }
            if avoid.any {
                for j in 0..<tw.count where (avoid.tolls && ef[j] & EdgeFlag.toll != 0) || (avoid.highways && rc[j] == 0) || (avoid.ferries && ef[j] & EdgeFlag.ferry != 0) {
                    w[at + j] = UInt32(min(Int(w[at + j]) * 10 + 60_000, Avoid.capMs))
                }
            }
            if floor.minor > 0 { for j in 0..<tw.count { w[at + j] += floor.preference(lengthDm: len[j], roadClass: rc[j], flags: ef[j]) } }
        }
        self.cells = cells; latlon = ll; self.first = first; self.tgt = tgt; self.w = w; revFirst = rf; revEdge = re; self.src = src; self.frontier = frontier
    }

    /// Takes roads out of `keep` until at most `most` are left: whole road classes, service roads first, never the highway level's (primary and up) or ferries.
    /// Returns how many are left and the largest class that was taken out (nil: none).
    func trim(_ keep: inout [Bool], _ files: [CellFile], to most: Int, _ say: (String) -> Void) throws -> (left: Int, class: UInt8?) {
        var n = keep.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard n > most else { return (n, nil) }
        var out: UInt8?
        var rc: [UInt8] = []
        rc.reserveCapacity(keep.count)
        for c in files.filter({ $0.level == "local" }) + files.filter({ $0.level != "local" }) { rc += try c.array("e_rc", as: UInt8.self) }
        guard rc.count == keep.count else { throw CellError.corrupt("road classes") }
        for least in stride(from: UInt8(9), through: 3, by: -1) where n > most {
            for e in keep.indices where keep[e] && rc[e] != 255 && rc[e] >= least { keep[e] = false; n -= 1 }
            out = least
            say("bound: over \(most) roads, class \(least) and smaller left out, \(n) left")
        }
        return (n, out)
    }

    func at(_ u: Int) -> (lat: Double, lon: Double) { (Double(latlon[2 * u]) * 1e-7, Double(latlon[2 * u + 1]) * 1e-7) }

    /// Least time from (`forward`) or to the place, for the nodes that can be on a route of `limit` ms between it and `other`; `.max` elsewhere.
    /// The place's own road is up to 500 m away, so every junction within 2 km counts as reached at once.
    func times(_ place: Coordinate, _ other: Coordinate, limit: UInt64, forward: Bool) -> [UInt32] {
        var t = [UInt32](repeating: .max, count: latlon.count / 2), h = WordHeap()
        let p = (lat: place.lat, lon: place.lon), q = (lat: other.lat, lon: other.lon), a = Int32(p.lat * 1e7), msPerKm = 3_600_000 / Self.vmaxKmh
        for u in 0..<t.count where abs(Int(latlon[2 * u]) - Int(a)) < 200_000 && CellSkeleton.km(at(u), p) <= 2 { t[u] = 0; h.push(0, u) }
        while !h.isEmpty {
            let (d, u) = h.pop()
            if d > UInt64(t[u]) { continue }
            if d + UInt64(max(0, CellSkeleton.km(at(u), q) - 2) * msPerKm) > limit { continue }
            if forward {
                for e in Int(first[u])..<Int(first[u + 1]) where tgt[e] != NONE { let v = Int(tgt[e]), x = d + UInt64(w[e]); if x < UInt64(t[v]) { t[v] = UInt32(x); h.push(x, v) } }
            } else {
                for i in Int(revFirst[u])..<Int(revFirst[u + 1]) { let e = Int(revEdge[i]), v = Int(src[e]), x = d + UInt64(w[e]); if x < UInt64(t[v]) { t[v] = UInt32(x); h.push(x, v) } }
            }
        }
        return t
    }

    /// The least time between two places over these roads, in ms; nil when it is over `limit`.
    func least(_ a: Coordinate, _ b: Coordinate, limit: UInt64) -> UInt64? {
        let f = times(a, b, limit: limit, forward: true), t = times(b, a, limit: limit, forward: false)
        return f.indices.lazy.filter { f[$0] != .max && t[$0] != .max }.map { UInt64(f[$0]) + UInt64(t[$0]) }.min().flatMap { $0 <= limit ? $0 : nil }
    }

    /// Marks in `keep` every road that a route of at most `limit` ms from `a` to `b` can use, and returns the local cells that are not loaded and that such a
    /// route could pass through: it would leave the known roads at one node and come back at another, no faster than `localKmh` in a straight line,
    /// and there no later than the known roads get to it.
    func mark(_ a: Coordinate, _ b: Coordinate, limit: UInt64, into keep: inout [Bool], zoom: Int, exists: (CellTile) -> Bool) -> Set<CellTile> {
        let f = times(a, b, limit: limit, forward: true), t = times(b, a, limit: limit, forward: false)
        for u in 0..<f.count where f[u] != .max {
            for e in Int(first[u])..<Int(first[u + 1]) where tgt[e] != NONE && t[Int(tgt[e])] != .max && UInt64(f[u]) + UInt64(w[e]) + UInt64(t[Int(tgt[e])]) <= limit { keep[e] = true }
        }
        // known nodes at or in each cell that is not loaded: where local roads lead into it, and its highway junctions
        var at: [CellTile: [Int]] = [:]
        for x in frontier where at[x.tile]?.last != x.node { at[x.tile, default: []].append(x.node) }
        let loaded = Set(cells.filter(\.local).map(\.key))
        for c in cells where !c.local {
            for u in c.nodes where f[u] != .max || t[u] != .max { let p = self.at(u), x = cellTile(lat: p.lat, lon: p.lon, zoom: zoom); if !loaded.contains(x) { at[x, default: []].append(u) } }
        }
        var out = Set<CellTile>()
        let msPerKm = 3_600_000 / Self.localKmh
        for (tile, nodes) in at where exists(tile) {
            let from = nodes.filter { f[$0] != .max }.sorted { f[$0] < f[$1] }, to = nodes.filter { t[$0] != .max }.sorted { t[$0] < t[$1] }
            search: for u in from {
                for v in to {
                    let least = UInt64(f[u]) + UInt64(t[v])
                    if least > limit { break }
                    if u == v { continue }
                    let across = UInt64(CellSkeleton.km(self.at(u), self.at(v)) * msPerKm)
                    if least + across <= limit, UInt64(f[u]) + across <= UInt64(f[v]) + Self.slackMs { out.insert(tile); break search }
                }
            }
        }
        return out
    }
}
