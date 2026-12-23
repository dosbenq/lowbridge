// The highway network of a whole cell set, small enough to ship with the app (docs/interfaces/graph_cells.md, "Long trips"): the `hw`
// level (motorway, trunk, primary) with every chain of road pieces between two junctions drawn as one line. It answers, before anything is
// downloaded, which part of the highway level a best route between two points can use. It is not used for the route itself.
import Foundation

public struct CellSkeleton {
    static let toll: UInt8 = 1, ferry: UInt8 = 2, motorway: UInt8 = 4
    /// Counts of the graph the cells were cut from: they tell whether this is the skeleton of the set in use.
    public let graphNodes: Int, graphEdges: Int
    let lat: [Float], lon: [Float]
    let first: [UInt32], tgt: [UInt32], ds: [UInt32], bits: [UInt8]  // forward CSR; time in 0.1 s
    /// How much of the edge's time is in towns, in 255ths, rounded down.
    let town: [UInt8]
    /// The towns of the whole set, for bounds over highways whose side streets are not loaded. nil in a file of version 1.
    public let towns: TownSquares?
    let revFirst: [UInt32], revEdge: [UInt32], src: [UInt32]
    public var nodeCount: Int { lat.count }
    public var edgeCount: Int { tgt.count }

    public func describes(_ index: CellIndex) -> Bool {
        (index.graph["nodes"] as? NSNumber)?.intValue == graphNodes && (index.graph["edges"] as? NSNumber)?.intValue == graphEdges
    }

    private init(nodes: Int, edges: Int, lat: [Float], lon: [Float], first: [UInt32], tgt: [UInt32], ds: [UInt32], bits: [UInt8], town: [UInt8], towns: TownSquares?) {
        self.town = town; self.towns = towns
        graphNodes = nodes; graphEdges = edges
        self.lat = lat; self.lon = lon; self.first = first; self.tgt = tgt; self.ds = ds; self.bits = bits
        let n = lat.count, m = tgt.count
        var s = [UInt32](repeating: 0, count: m), rf = [UInt32](repeating: 0, count: n + 1), re = s
        for u in 0..<n { for e in Int(first[u])..<Int(first[u + 1]) { s[e] = UInt32(u); rf[Int(tgt[e]) + 1] += 1 } }
        for i in 0..<n { rf[i + 1] += rf[i] }
        var fill = rf
        for e in 0..<m { let t = Int(tgt[e]); re[Int(fill[t])] = UInt32(e); fill[t] += 1 }
        src = s; revFirst = rf; revEdge = re
    }

    // MARK: file

    /// "LBSK", then LEB128 varints: version, graph nodes, graph edges, n, m; per node (lat, lon in 1e-4 degrees as zigzag differences,
    /// out-degree); per edge (target minus source, zigzag; time in 0.1 s; bits; from version 2 its share in towns); from version 2 the town squares
    /// (TownSquares.swift). Stored xz-compressed or as is.
    public func encoded() -> Data {
        var d = Data("LBSK".utf8)
        func put(_ v: Int) { var z = UInt64(v); while z >= 0x80 { d.append(UInt8(z & 0x7F) | 0x80); z >>= 7 }; d.append(UInt8(z)) }
        func zig(_ v: Int) { put((v << 1) ^ (v >> 63)) }
        for v in [towns == nil ? 1 : 2, graphNodes, graphEdges, nodeCount, edgeCount] { put(v) }
        var la = 0, lo = 0
        for i in 0..<nodeCount {
            let a = Int((Double(lat[i]) * 1e4).rounded()), b = Int((Double(lon[i]) * 1e4).rounded())
            zig(a - la); zig(b - lo); la = a; lo = b
            put(Int(first[i + 1] - first[i]))
        }
        for e in 0..<edgeCount { zig(Int(tgt[e]) - Int(src[e])) }
        for e in 0..<edgeCount { put(Int(ds[e])) }
        d.append(contentsOf: bits)
        if let towns { d.append(contentsOf: town); d.append(towns.encoded()) }
        return d
    }

    public init(data stored: Data, decode: (Data) throws -> Data = CellStore.defaultDecode) throws {
        let b = [UInt8](try decode(stored))
        guard b.count > 4, Array(b[0..<4]) == Array("LBSK".utf8) else { throw CellError.corrupt("not a highway skeleton") }
        var p = 4
        func get() throws -> Int {
            var z: UInt64 = 0, s: UInt64 = 0
            while true {
                guard p < b.count, s < 63 else { throw CellError.truncated }
                let c = b[p]; p += 1
                z |= UInt64(c & 0x7F) << s
                if c < 0x80 { return Int(z) }
                s += 7
            }
        }
        func zig() throws -> Int { let z = try get(); return (z >> 1) ^ -(z & 1) }
        let version = try get()
        guard version == 1 || version == 2 else { throw CellError.corrupt("highway skeleton version") }
        let gn = try get(), ge = try get(), n = try get(), m = try get()
        guard n <= b.count, m <= b.count else { throw CellError.truncated }
        var lat = [Float](), lon = [Float](), first: [UInt32] = [0], la = 0, lo = 0
        lat.reserveCapacity(n); lon.reserveCapacity(n); first.reserveCapacity(n + 1)
        for _ in 0..<n {
            la += try zig(); lo += try zig()
            lat.append(Float(Double(la) * 1e-4)); lon.append(Float(Double(lo) * 1e-4))
            first.append(first.last! + UInt32(try get()))
        }
        guard Int(first[n]) == m else { throw CellError.corrupt("highway skeleton edges") }
        var tgt = [UInt32](repeating: 0, count: m), ds = tgt
        for u in 0..<n { for e in Int(first[u])..<Int(first[u + 1]) {
            let t = u + (try zig())
            guard t >= 0, t < n else { throw CellError.corrupt("highway skeleton target") }
            tgt[e] = UInt32(t)
        } }
        for e in 0..<m { ds[e] = UInt32(truncatingIfNeeded: try get()) }
        guard version == 1 ? p + m == b.count : p + 2 * m < b.count else { throw CellError.truncated }
        let bits = Array(b[p..<(p + m)]), town = version == 1 ? [UInt8](repeating: 0, count: m) : Array(b[(p + m)..<(p + 2 * m)])
        self.init(nodes: gn, edges: ge, lat: lat, lon: lon, first: first, tgt: tgt, ds: ds, bits: bits, town: town,
                  towns: version == 1 ? nil : try TownSquares(encoded: Data(b[(p + 2 * m)...])))
    }

    // MARK: build

    /// From the `hw` cells of a set. `maxStepKm`: a chain keeps a node at least this often, so the straight lines stay near the roads.
    public init(cells store: CellStore, level: String = "hw", maxStepKm: Double = 5) throws {
        let towns = try TownSquares(cells: store)
        var id: [UInt64: UInt32] = [:], ll: [Int32] = [], et0: [Bool] = []
        var es: [UInt32] = [], ew: [UInt32] = [], eb: [UInt8] = [], tk: [UInt64] = []
        for r in store.index.allRows.filter({ $0.level == level }).sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) {
            guard let c = try store.cell(level, r.x, r.y) else { continue }
            let a = try CellArrays(c)
            var k = 0
            for u in 0..<a.osm.count {
                let g = UInt32(ll.count / 2)
                id[a.osm[u]] = g
                ll.append(a.latlon[2 * u]); ll.append(a.latlon[2 * u + 1])
                let inTown = towns.contains((Double(a.latlon[2 * u]) * 1e-7, Double(a.latlon[2 * u + 1]) * 1e-7))
                for j in Int(a.first[u])..<Int(a.first[u + 1]) {
                    if a.tgt[j] == NONE { while Int(a.bEdge[k]) < j { k += 1 }; tk.append(a.bOsm[k]) } else { tk.append(a.osm[Int(a.tgt[j])]) }
                    es.append(g); ew.append(a.w[j]); et0.append(inTown)
                    eb.append((a.eflags[j] & EdgeFlag.toll != 0 ? Self.toll : 0) | (a.eflags[j] & EdgeFlag.ferry != 0 ? Self.ferry : 0) | (a.rc[j] == 0 ? Self.motorway : 0))
                }
            }
            store.clearCache()
        }
        let n = ll.count / 2
        // forward and reverse lists over the edges whose target exists
        var et = [UInt32](repeating: NONE, count: es.count)
        for e in 0..<es.count { if let t = id[tk[e]] { et[e] = t } }
        id = [:]; tk = []
        var ff = [Int](repeating: 0, count: n + 1), rf = ff
        for e in 0..<es.count where et[e] != NONE && et[e] != es[e] { ff[Int(es[e]) + 1] += 1; rf[Int(et[e]) + 1] += 1 }
        for i in 0..<n { ff[i + 1] += ff[i]; rf[i + 1] += rf[i] }
        var fe = [UInt32](repeating: 0, count: ff[n]), re = fe, f2 = ff, r2 = rf
        for e in 0..<es.count where et[e] != NONE && et[e] != es[e] {
            fe[f2[Int(es[e])]] = UInt32(e); f2[Int(es[e])] += 1; re[r2[Int(et[e])]] = UInt32(e); r2[Int(et[e])] += 1
        }
        var gone = [Bool](repeating: false, count: n)
        func neighbours(_ u: Int) -> [UInt32] {
            var out: [UInt32] = []
            for i in ff[u]..<ff[u + 1] { let v = et[Int(fe[i])]; if !gone[Int(v)] && !out.contains(v) { out.append(v) } }
            for i in rf[u]..<rf[u + 1] { let v = es[Int(re[i])]; if !gone[Int(v)] && !out.contains(v) { out.append(v) } }
            return out
        }
        // dead ends go, again and again: no route between two other places uses them
        var queue = (0..<n).filter { neighbours($0).count <= 1 }
        while let u = queue.popLast() {
            if gone[u] { continue }
            let nb = neighbours(u)
            if nb.count > 1 { continue }
            gone[u] = true
            for v in nb where neighbours(Int(v)).count <= 1 { queue.append(Int(v)) }
        }
        var kept = [Bool](repeating: false, count: n)
        for u in 0..<n where !gone[u] && neighbours(u).count != 2 { kept[u] = true }
        func km(_ a: Int, _ b: Int) -> Double {
            hypot(Double(ll[2 * a] - ll[2 * b]) * 1e-7 * 110.574, Double(ll[2 * a + 1] - ll[2 * b + 1]) * 1e-7 * 111.32 * cos(Double(ll[2 * a]) * 1e-7 * .pi / 180))
        }
        var walked = [Bool](repeating: false, count: n)
        for u in 0..<n where kept[u] {
            for v0 in neighbours(u) {
                var last = u, prev = u, v = Int(v0)
                while !kept[v] && !walked[v] {
                    walked[v] = true
                    guard let x = neighbours(v).first(where: { Int($0) != prev }) else { break }
                    if km(last, v) >= maxStepKm { kept[v] = true; last = v }
                    prev = v; v = Int(x)
                }
            }
        }
        // one edge per chain and direction
        let order = (0..<n).filter { kept[$0] }.sorted {
            let a = (ll[2 * $0] / 2_500_000, ll[2 * $0 + 1]), b = (ll[2 * $1] / 2_500_000, ll[2 * $1 + 1]); return a < b
        }
        var new = [UInt32](repeating: NONE, count: n)
        for (i, u) in order.enumerated() { new[u] = UInt32(i) }
        var first: [UInt32] = [0], tgt: [UInt32] = [], ds: [UInt32] = [], bits: [UInt8] = [], town: [UInt8] = []
        for u in order {
            var best: [UInt32: (UInt64, UInt8, UInt64)] = [:]
            for i in ff[u]..<ff[u + 1] {
                var e = Int(fe[i]), prev = u, w: UInt64 = 0, b: UInt8 = 0, inTown: UInt64 = 0, steps = 0
                while !gone[Int(et[e])] {
                    w += UInt64(ew[e]); b |= eb[e]; if et0[e] { inTown += UInt64(ew[e]) }; steps += 1
                    let v = Int(et[e])
                    if kept[v] { if v != u, w < best[new[v]]?.0 ?? .max { best[new[v]] = (w, b, inTown) }; break }
                    var next = -1
                    for q in ff[v]..<ff[v + 1] { let c = Int(fe[q]); if Int(et[c]) != prev, !gone[Int(et[c])], next < 0 || ew[c] < ew[next] { next = c } }
                    if next < 0 || steps > 1_000_000 { break }  // a one-way that nothing leaves
                    prev = v; e = next
                }
            }
            for (t, x) in best.sorted(by: { $0.key < $1.key }) { tgt.append(t); ds.append(UInt32(min(x.0 / 100, 0xFFFF_FFFF))); bits.append(x.1); town.append(x.0 == 0 ? 0 : UInt8(x.2 * 255 / x.0)) }
            first.append(UInt32(tgt.count))
        }
        let g = store.index.graph
        self.init(nodes: (g["nodes"] as? NSNumber)?.intValue ?? 0, edges: (g["edges"] as? NSNumber)?.intValue ?? 0,
                  lat: order.map { Float(Double(ll[2 * $0]) * 1e-7) }, lon: order.map { Float(Double(ll[2 * $0 + 1]) * 1e-7) },
                  first: first, tgt: tgt, ds: ds, bits: bits, town: town, towns: towns)
    }

    // MARK: search

    /// What the skeleton knows about one trip: the least time from the start and to the end at every node.
    struct Trip {
        let sk: CellSkeleton, from: [UInt32], to: [UInt32], weight: [UInt32]
        /// Least highway time of the trip in seconds, driving to and from the highways included (a lower estimate).
        let seconds: Double
        /// The best way, as points (the two places included), and its nodes.
        let path: [(lat: Double, lon: Double)], nodes: [Int]

        /// The tiles of every highway that a trip of at most `seconds` can use.
        func corridor(within seconds: Double, zoom: Int) -> TileSet {
            var out = TileSet(zoom: zoom)
            let most = UInt64(max(0, seconds) * 10)
            for u in 0..<sk.nodeCount where from[u] != .max {
                for e in Int(sk.first[u])..<Int(sk.first[u + 1]) {
                    let v = Int(sk.tgt[e])
                    guard to[v] != .max, UInt64(from[u]) + UInt64(weight[e]) + UInt64(to[v]) <= most else { continue }
                    let a = sk.point(u), b = sk.point(v), k = max(1, Int(CellSkeleton.km(a, b) / 2))
                    for i in 0...k {
                        let f = Double(i) / Double(k), p = (lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f)
                        // the road is near the straight line, not on it: a tile whose edge is close counts too
                        let dy = 1.5 / 110.574, dx = 1.5 / (111.32 * cos(p.lat * .pi / 180))
                        out.insert([p, (p.lat - dy, p.lon - dx), (p.lat - dy, p.lon + dx), (p.lat + dy, p.lon - dx), (p.lat + dy, p.lon + dx)])
                    }
                }
            }
            return out
        }
    }

    func point(_ u: Int) -> (lat: Double, lon: Double) { (Double(lat[u]), Double(lon[u])) }
    static func km(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double {
        hypot((a.lat - b.lat) * 110.574, (a.lon - b.lon) * 111.32 * cos((a.lat + b.lat) / 2 * .pi / 180))
    }

    /// Reaching the highways: straight to any skeleton node nearby at this speed, which local roads do not beat.
    static let accessKmh = 100.0

    /// nil when no highway connects the two places.
    func trip(_ o: Coordinate, _ d: Coordinate, avoid: (tolls: Bool, highways: Bool, ferries: Bool) = (false, false, false), floor: SearchFloor = SearchFloor(plain: true),
              reachKm: Double = 15, ordinary: Double = 1) -> Trip? {
        var w = ds
        // A chain (5 km or so) that is a motorway only in part counts as one: at most a few seconds too many where the class changes.
        let other = floor.otherHighway * ordinary, otherInTown = floor.otherHighwayInTown * ordinary
        if floor.hasTowns || floor.motorway != 1 || other != 1 {
            for e in 0..<w.count where bits[e] & Self.ferry == 0 {
                let m = bits[e] & Self.motorway != 0, out = m ? floor.motorway : other, t = Double(town[e]) / 255
                w[e] = UInt32(Double(w[e]) * (out + t * ((m ? floor.motorwayInTown : otherInTown) - out)))
            }
        }
        let mask = (avoid.tolls ? Self.toll : 0) | (avoid.highways ? Self.motorway : 0) | (avoid.ferries ? Self.ferry : 0)
        if mask != 0 { for e in 0..<w.count where bits[e] & mask != 0 { w[e] = UInt32(min(UInt64(w[e]) * 10 + 600, 500_000)) } }  // as Avoid.swift
        func seeds(_ c: Coordinate) -> [(Int, UInt32)] {
            let p = (lat: c.lat, lon: c.lon)
            var r = reachKm
            while r <= 500 {
                var out: [(Int, UInt32)] = []
                let dlat = Float(r / 110.574), la = Float(c.lat)
                for u in 0..<nodeCount where abs(lat[u] - la) <= dlat { let k = Self.km(p, point(u)); if k <= r { out.append((u, UInt32(k / Self.accessKmh * 36000))) } }
                if out.count >= 3 { return out }
                r *= 2
            }
            return []
        }
        let a = seeds(o), b = seeds(d)
        if a.isEmpty || b.isEmpty { return nil }
        func dijkstra(_ s: [(Int, UInt32)], forward: Bool) -> [UInt32] {
            var dist = [UInt32](repeating: .max, count: nodeCount), h = MinHeap()
            for (u, c) in s where c < dist[u] { dist[u] = c; h.push(Entry(key: Int64(c), state: UInt32(u))) }
            while !h.isEmpty {
                let t = h.pop(), u = Int(t.state)
                if t.key > Int64(dist[u]) { continue }
                func relax(_ v: Int, _ e: Int) {
                    let nd = t.key + Int64(w[e])
                    if nd < Int64(dist[v]) { dist[v] = UInt32(nd); h.push(Entry(key: nd, state: UInt32(v))) }
                }
                if forward { for e in Int(first[u])..<Int(first[u + 1]) { relax(Int(tgt[e]), e) } }
                else { for i in Int(revFirst[u])..<Int(revFirst[u + 1]) { let e = Int(revEdge[i]); relax(Int(src[e]), e) } }
            }
            return dist
        }
        let f = dijkstra(a, forward: true), t = dijkstra(b, forward: false)
        var best = UInt64.max, at = -1
        for u in 0..<nodeCount where f[u] != .max && t[u] != .max { let c = UInt64(f[u]) + UInt64(t[u]); if c < best { best = c; at = u } }
        guard at >= 0 else { return nil }
        // walk both ways from the meeting node along edges that explain the times
        // (a very short link can take 0.0 s, so a node is not gone through twice)
        var on: Set<Int> = [at]
        func before(_ v: Int) -> Int? {
            for i in Int(revFirst[v])..<Int(revFirst[v + 1]) {
                let e = Int(revEdge[i]), x = Int(src[e])
                if f[x] != .max && !on.contains(x) && UInt64(f[x]) + UInt64(w[e]) == UInt64(f[v]) { return x }
            }
            return nil
        }
        func after(_ v: Int) -> Int? {
            for e in Int(first[v])..<Int(first[v + 1]) {
                let x = Int(tgt[e])
                if t[x] != .max && !on.contains(x) && UInt64(t[x]) + UInt64(w[e]) == UInt64(t[v]) { return x }
            }
            return nil
        }
        var back: [Int] = [], u = at
        while let x = before(u) { back.append(x); on.insert(x); u = x }
        var nodes = Array(back.reversed())
        nodes.append(at)
        u = at
        while let x = after(u) { nodes.append(x); on.insert(x); u = x }
        let path = nodes.map { point($0) }
        return Trip(sk: self, from: f, to: t, weight: w, seconds: Double(best) / 10, path: [(o.lat, o.lon)] + path + [(d.lat, d.lon)], nodes: nodes)
    }
}
