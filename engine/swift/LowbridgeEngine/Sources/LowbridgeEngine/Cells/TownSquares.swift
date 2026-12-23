// Which 0.01 degree squares of the country are towns, as `IntersectionModel` tells them from the junctions of every road (docs/interfaces/graph_cells.md,
// "Long trips"). A long trip is bounded on highways whose side streets are not loaded: without this table each town on them looks like open country.
import Foundation

public struct TownSquares {
    /// Junctions per km2 from which a square is in it.
    public let density: Double
    let squares: Set<Int64>
    public var count: Int { squares.count }

    func contains(_ c: (lat: Double, lon: Double)) -> Bool { squares.contains(IntersectionModel.densityCell(c)) }

    /// From every local cell of a set: a junction has three neighbours or more, over roads of either direction and also in other cells.
    public init(cells store: CellStore, density: Double = IntersectionParams().urban_junctions_per_km2) throws {
        var perSquare: [Int64: Int] = [:], at: [UInt64: Int64] = [:], around: [UInt64: Set<UInt64>] = [:]
        for r in store.index.allRows.filter({ $0.level == "local" }) {
            try autoreleasepool {
                guard let c = try store.cell("local", r.x, r.y) else { return }
                let a = try CellArrays(c), n = a.osm.count
                var nb = [[UInt64]](repeating: [], count: n), edge = [Bool](repeating: false, count: n), k = 0
                for u in 0..<n { for j in Int(a.first[u])..<Int(a.first[u + 1]) {
                    if a.tgt[j] == NONE {
                        while Int(a.bEdge[k]) < j { k += 1 }
                        nb[u].append(a.bOsm[k]); edge[u] = true
                        around[a.bOsm[k], default: []].insert(a.osm[u])
                    } else { let v = Int(a.tgt[j]); nb[u].append(a.osm[v]); nb[v].append(a.osm[u]) }
                } }
                for u in 0..<n {
                    let sq = IntersectionModel.densityCell((Double(a.latlon[2 * u]) * 1e-7, Double(a.latlon[2 * u + 1]) * 1e-7))
                    if Set(nb[u]).count >= 3 { perSquare[sq, default: 0] += 1 } else { at[a.osm[u]] = sq; if edge[u] || !nb[u].isEmpty { around[a.osm[u], default: []].formUnion(nb[u]) } }
                }
            }
            store.clearCache()
        }
        for (id, sq) in at where (around[id]?.count ?? 0) >= 3 { perSquare[sq, default: 0] += 1 }
        squares = Set(perSquare.filter { sq, n in Double(n) / Self.km2(sq) >= density }.keys)
        self.density = density
    }
    /// The engine takes a square's area at the latitude of each road's start. Here it is the largest it can be, so that a square of the table is a town for every road
    /// in it: the bound must not charge a road more than the engine does.
    static func km2(_ sq: Int64) -> Double { 1.1132 * cos(min(abs(Double(sq >> 32)), abs(Double(sq >> 32) + 1)) * 0.01 * .pi / 180) * 1.1057 }

    init(encoded d: Data) throws {
        let b = [UInt8](d)
        var p = 0
        func get() throws -> Int {
            var z: UInt64 = 0, s: UInt64 = 0
            while true {
                guard p < b.count, s < 63 else { throw CellError.truncated }
                let c = b[p]; p += 1; z |= UInt64(c & 0x7F) << s
                if c < 0x80 { return Int(z) }
                s += 7
            }
        }
        density = Double(try get()) / 10
        var out: Set<Int64> = [], lat = 0
        for _ in 0..<(try get()) {
            lat += try get()
            var lon = -18_000
            for _ in 0..<(try get()) {
                lon += try get()
                let n = try get()
                guard lat < 9_000, lon + n <= 18_000 else { throw CellError.corrupt("town squares") }
                for x in lon..<(lon + n) { out.insert(Int64(lat) << 32 | Int64(Int32(x)) & 0xFFFF_FFFF) }
                lon += n
            }
        }
        guard p == b.count else { throw CellError.corrupt("town squares") }
        squares = out
    }

    /// Squares as runs along a row of latitude: LEB128 differences.
    func encoded() -> Data {
        var d = Data()
        func put(_ v: Int) { var z = UInt64(v); while z >= 0x80 { d.append(UInt8(z & 0x7F) | 0x80); z >>= 7 }; d.append(UInt8(z)) }
        let rows = Dictionary(grouping: squares) { $0 >> 32 }.mapValues { $0.map { Int(Int32(truncatingIfNeeded: $0)) }.sorted() }
        put(Int((density * 10).rounded())); put(rows.count)
        var lat = 0
        for (la, xs) in rows.sorted(by: { $0.key < $1.key }) {
            var runs: [(Int, Int)] = []
            for x in xs { if let l = runs.last, l.0 + l.1 == x { runs[runs.count - 1].1 += 1 } else { runs.append((x, 1)) } }
            put(Int(la) - lat); lat = Int(la); put(runs.count)
            var lon = -18_000
            for r in runs { put(r.0 - lon); put(r.1); lon = r.0 + r.1 }
        }
        return d
    }
}

extension TownSquares {
    /// Every road of a whole graph: does the table say of its square what the engine says of the road? For `lowbridge-cells towns`.
    public func check(graph path: String, inside b: [Double]?) throws -> String {
        let g = try Graph(path: path), m = IntersectionModel(g, IntersectionParams())
        var town = 0, country = 0, missing = 0, extra = 0
        for u in 0..<g.nodeCount {
            let c = g.coord(node: u)
            if let b, c.lon < b[0] || c.lat < b[1] || c.lon > b[2] || c.lat > b[3] { continue }
            let has = contains(c)
            for e in g.outEdges(u) {
                switch (m.density(e) >= density, has) { case (true, true): town += 1; case (false, false): country += 1; case (true, false): missing += 1; default: extra += 1 }
            }
        }
        return "roads: \(town) town and \(country) country in both, \(missing) town only in the engine, \(extra) only in the table"
    }
}
