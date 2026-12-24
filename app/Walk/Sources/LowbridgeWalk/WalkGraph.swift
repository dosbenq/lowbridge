import Foundation

/// Metres between two points that are close enough for the earth to be flat.
func metres(_ a: WalkPoint, _ b: WalkPoint) -> Double {
    let k = 111_320.0, dx = (b.lon - a.lon) * k * cos((a.lat + b.lat) / 2 * .pi / 180), dy = (b.lat - a.lat) * k
    return (dx * dx + dy * dy).squareRoot()
}

/// Compass bearing from `a` to `b`, 0..<360.
func bearing(_ a: WalkPoint, _ b: WalkPoint) -> Double {
    let dx = (b.lon - a.lon) * cos((a.lat + b.lat) / 2 * .pi / 180), dy = b.lat - a.lat
    let d = atan2(dx, dy) * 180 / .pi
    return d < 0 ? d + 360 : d
}

/// The nearest point of segment `a`-`b` to `p`, as a fraction of the way from `a`, and its distance.
func project(_ p: WalkPoint, _ a: WalkPoint, _ b: WalkPoint) -> (t: Double, point: WalkPoint, distance_m: Double) {
    let k = cos(p.lat * .pi / 180)
    let ux = (b.lon - a.lon) * k, uy = b.lat - a.lat, px = (p.lon - a.lon) * k, py = p.lat - a.lat
    let n = ux * ux + uy * uy
    let t = n == 0 ? 0 : max(0, min(1, (px * ux + py * uy) / n))
    let q = WalkPoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
    return (t, q, metres(p, q))
}

/// The loaded tiles joined on OSM node ids. Every piece of a way between two nodes is one edge, walked either way.
struct WalkGraph {
    struct Way { var id: Int64; var kind: WayKind; var bits: WayBits; var name: String }
    struct Edge { var a: Int32; var b: Int32; var way: Int32; var length_m: Float }

    var points: [WalkPoint] = []
    var nodeBits: [NodeBits] = []
    var ways: [Way] = []
    var edges: [Edge] = []
    var first: [Int32] = []  // out-edges of node n are incident[first[n]..<first[n+1]]
    var incident: [Int32] = []
    var component: [Int32] = []

    init(_ tiles: [WalkTile]) {
        var node: [Int64: Int32] = [:]
        var wayIndex: [Int64: Int32] = [:]
        var seen = Set<UInt64>()
        for t in tiles {
            var map = [Int32](repeating: 0, count: t.nodeIDs.count)
            for (i, id) in t.nodeIDs.enumerated() {
                if let n = node[id] { map[i] = n; continue }
                let n = Int32(points.count)
                node[id] = n
                map[i] = n
                points.append(WalkPoint(lat: Double(t.lat[i]) / 1e6, lon: Double(t.lon[i]) / 1e6))
                nodeBits.append(t.nodeBits[i])
            }
            for w in t.ways {
                let wi: Int32
                if let have = wayIndex[w.id] { wi = have } else {
                    wi = Int32(ways.count)
                    wayIndex[w.id] = wi
                    ways.append(Way(id: w.id, kind: w.kind, bits: w.bits, name: w.name))
                }
                for k in 0..<(w.nodes.count - 1) {
                    let a = map[Int(w.nodes[k])], b = map[Int(w.nodes[k + 1])]
                    if a == b { continue }
                    let key = UInt64(UInt32(min(a, b))) << 32 | UInt64(UInt32(max(a, b)))
                    if !seen.insert(key).inserted { continue }
                    edges.append(Edge(a: a, b: b, way: wi, length_m: Float(metres(points[Int(a)], points[Int(b)]))))
                }
            }
        }
        first = [Int32](repeating: 0, count: points.count + 1)
        for e in edges { first[Int(e.a) + 1] += 1; first[Int(e.b) + 1] += 1 }
        for i in 1..<first.count { first[i] += first[i - 1] }
        var next = first
        incident = [Int32](repeating: 0, count: edges.count * 2)
        for (i, e) in edges.enumerated() {
            incident[Int(next[Int(e.a)])] = Int32(i); next[Int(e.a)] += 1
            incident[Int(next[Int(e.b)])] = Int32(i); next[Int(e.b)] += 1
        }
        component = [Int32](repeating: -1, count: points.count)
        var stack: [Int32] = [], c: Int32 = 0
        for s in 0..<points.count where component[s] < 0 {
            component[s] = c
            stack = [Int32(s)]
            while let v = stack.popLast() {
                if nodeBits[Int(v)].contains(.blocked) { continue }
                for ei in edgesAt(v) {
                    let o = other(ei, v)
                    if component[Int(o)] < 0 { component[Int(o)] = c; stack.append(o) }
                }
            }
            c += 1
        }
    }

    func edgesAt(_ n: Int32) -> ArraySlice<Int32> { incident[Int(first[Int(n)])..<Int(first[Int(n) + 1])] }
    func other(_ e: Int32, _ n: Int32) -> Int32 { edges[Int(e)].a == n ? edges[Int(e)].b : edges[Int(e)].a }

    struct Snap { var edge: Int32; var t: Double; var point: WalkPoint; var distance_m: Double }

    /// The nearest place on each connected piece of the network within `reach_m` of `p`, so that an isolated path next to the point
    /// does not strand the walk. Driveways and parking aisles count as a little further off than they are.
    func snaps(_ p: WalkPoint, reach_m: Double) -> [Int32: Snap] {
        var best: [Int32: (Snap, Double)] = [:]
        let dLat = reach_m / 111_320, dLon = dLat / max(0.2, cos(p.lat * .pi / 180))
        for (i, e) in edges.enumerated() {
            let a = points[Int(e.a)], b = points[Int(e.b)]
            if min(a.lat, b.lat) > p.lat + dLat || max(a.lat, b.lat) < p.lat - dLat { continue }
            if min(a.lon, b.lon) > p.lon + dLon || max(a.lon, b.lon) < p.lon - dLon { continue }
            let q = project(p, a, b)
            if q.distance_m > reach_m { continue }
            let w = ways[Int(e.way)]
            let score = q.distance_m + (w.bits.contains(.minor) ? 10 : 0) + (w.bits.contains(.tunnel) || w.bits.contains(.bridge) ? 15 : 0)
            let c = nodeBits[Int(e.a)].contains(.blocked) ? component[Int(e.b)] : component[Int(e.a)]
            if score < best[c]?.1 ?? .infinity { best[c] = (Snap(edge: Int32(i), t: q.t, point: q.point, distance_m: q.distance_m), score) }
        }
        return best.mapValues { $0.0 }
    }
}
