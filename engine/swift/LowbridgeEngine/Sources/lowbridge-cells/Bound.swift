// Whole-graph references for trips across the country on a machine that cannot hold an engine over 87 million edges (results/nav/NAV-1.md).
//
// The search charges a road at least `SearchFloor.weight` (NAV-3). So with f(u) the least sum of that from the start to u and b(v) from v to the end, over
// EVERY road of the lower 48, a road with f(u) + w + b(v) > T is on no route that costs the search T
// or less. T is what the route found from cells cost it. The cells that hold no other road cannot hold a better route, and are left out;
// the reference is then the engine's route on all roads of all cells that are left.
import Foundation
import LowbridgeEngine

/// A `.graph` file read in place: clean file pages, no copies.
struct MappedGraph {
    let p: UnsafeRawPointer, n: Int, m: Int, off: [UInt32: Int]
    init(path: String) throws {
        let d = try NSData(contentsOfFile: path, options: .alwaysMapped)
        p = Unmanaged.passRetained(d).takeUnretainedValue().bytes  // kept for the life of the process
        n = Int(p.loadUnaligned(fromByteOffset: 12, as: UInt32.self)); m = Int(p.loadUnaligned(fromByteOffset: 16, as: UInt32.self))
        var o: [UInt32: Int] = [:]
        for k in 0..<Int(p.loadUnaligned(fromByteOffset: 8, as: UInt32.self)) { o[p.loadUnaligned(fromByteOffset: 32 + 32 * k, as: UInt32.self)] = Int(p.loadUnaligned(fromByteOffset: 40 + 32 * k, as: UInt64.self)) }
        off = o
    }
    /// Junctions (three neighbours or more) per 0.01 degree cell, as `IntersectionModel` counts them: what tells town from country (NAV-3).
    func junctions() -> [Int64: Int32] {
        let nodes = off[1]!, first = off[3]!, edges = off[4]!, revFirst = off[5]!, rev = off[6]!
        var out: [Int64: Int32] = [:], nb: [UInt32] = []
        for u in 0..<n {
            nb.removeAll(keepingCapacity: true)
            for e in Int(u32(first + 4 * u))..<Int(u32(first + 4 * u + 4)) { let v = u32(edges + 32 * e); if !nb.contains(v) { nb.append(v) } }
            for i in Int(u32(revFirst + 4 * u))..<Int(u32(revFirst + 4 * u + 4)) { let v = u32(rev + 8 * i); if !nb.contains(v) { nb.append(v) } }
            if nb.count >= 3 { out[cell(nodes, u), default: 0] += 1 }
        }
        return out
    }
    func cell(_ nodes: Int, _ u: Int) -> Int64 {
        let la = Double(p.loadUnaligned(fromByteOffset: nodes + 8 * u, as: Int32.self)) * 1e-7, lo = Double(p.loadUnaligned(fromByteOffset: nodes + 8 * u + 4, as: Int32.self)) * 1e-7
        return Int64((la / 0.01).rounded(.down)) << 32 | Int64(Int32((lo / 0.01).rounded(.down))) & 0xFFFF_FFFF
    }
    func u32(_ at: Int) -> UInt32 { p.loadUnaligned(fromByteOffset: at, as: UInt32.self) }
}

/// Min-heap of (time, node) packed into one word.
struct WordHeap {
    var a: [UInt64] = []
    mutating func push(_ x: UInt64) {
        a.append(x)
        var i = a.count - 1
        while i > 0 { let q = (i - 1) >> 1; if a[q] <= x { break }; a[i] = a[q]; i = q }
        a[i] = x
    }
    mutating func pop() -> UInt64 {
        let top = a[0], x = a.removeLast(), n = a.count
        if n > 0 {
            var i = 0
            while true { var c = 2 * i + 1; if c >= n { break }; if c + 1 < n && a[c + 1] < a[c] { c += 1 }; if a[c] >= x { break }; a[i] = a[c]; i = c }
            a[i] = x
        }
        return top
    }
}

/// The zoom-10 tiles that can hold a road of a route from `o` to `d` of at most `ms`, or that such a road's costs depend on
/// (within 1.1 km, and wherever another road of its junctions leads).
/// `avoid`: roads the trip would rather not use count at the search's price, ten times their time and a minute (Avoid.swift); `ms` then holds that price too.
func tilesOfRoutes(_ g: MappedGraph, _ o: Coordinate, _ d: Coordinate, within ms: Double, avoid: RouteOptions? = nil, floor: SearchFloor, junctions: [Int64: Int32]) -> (tiles: Set<CellTile>, least: Double, edges: Int) {
    let nodes = g.off[1]!, first = g.off[3]!, edges = g.off[4]!, revFirst = g.off[5]!, rev = g.off[6]!
    let tolls = avoid?.avoid_tolls ?? false, highways = avoid?.avoid_highways ?? false, ferries = avoid?.avoid_ferries ?? false, any = tolls || highways || ferries
    func town(_ u: Int) -> Bool {
        let la = Double(g.p.loadUnaligned(fromByteOffset: nodes + 8 * u, as: Int32.self)) * 1e-7
        return Double(junctions[g.cell(nodes, u)] ?? 0) / (1.1132 * cos(la * .pi / 180) * 1.1057) >= floor.urbanJunctionsPerKm2
    }
    func weight(_ e: Int, _ town: Bool) -> UInt64 {
        let at = edges + 32 * e
        let flags = g.p.loadUnaligned(fromByteOffset: at + 26, as: UInt16.self), rc = g.p.loadUnaligned(fromByteOffset: at + 28, as: UInt8.self)
        let w = UInt64(floor.weight(g.u32(at + 4), roadClass: rc, flags: flags, town: town)), minor = UInt64(floor.preference(lengthDm: g.u32(at + 8), roadClass: rc, flags: flags))
        if !any { return w + minor }
        let hit = (tolls && flags & EdgeFlag.toll != 0) || (highways && rc == 0) || (ferries && flags & EdgeFlag.ferry != 0)
        return (hit ? min(w * 10 + 60_000, 50_000_000) : w) + minor
    }
    func at(_ u: Int) -> (lat: Double, lon: Double) {
        (Double(g.p.loadUnaligned(fromByteOffset: nodes + 8 * u, as: Int32.self)) * 1e-7, Double(g.p.loadUnaligned(fromByteOffset: nodes + 8 * u + 4, as: Int32.self)) * 1e-7)
    }
    // The point's own road is up to 500 m away: every junction within about 2 km starts at no cost. (A trip that starts in the middle of a road
    // longer than that would need more; the trips here start in towns.)
    func near(_ c: Coordinate) -> [Int] {
        var out: [Int] = []
        for u in 0..<g.n { let q = at(u); if abs(q.lat - c.lat) < 0.02 && abs(q.lon - c.lon) < 0.025 { out.append(u) } }
        return out
    }
    let most = UInt64(ms.rounded(.up))
    var f = [UInt32](repeating: .max, count: g.n), h = WordHeap()
    for u in near(o) { f[u] = 0; h.push(UInt64(u)) }
    while !h.a.isEmpty {
        let x = h.pop(), t = x >> 32, u = Int(x & 0xFFFF_FFFF)
        if t > UInt64(f[u]) { continue }
        let inTown = town(u)
        for e in Int(g.u32(first + 4 * u))..<Int(g.u32(first + 4 * u + 4)) {
            let v = Int(g.u32(edges + 32 * e)), nt = t + weight(e, inTown)
            if nt <= most && nt < UInt64(f[v]) { f[v] = UInt32(nt); h.push(nt << 32 | UInt64(v)) }
        }
    }
    // backwards only over roads that can still be within the time
    let ends = near(d)
    let least = ends.map { f[$0] }.min() ?? .max
    var b = [UInt32](repeating: .max, count: g.n), tiles = Set<CellTile>(), count = 0
    h = WordHeap()
    for u in ends { b[u] = 0; h.push(UInt64(u)) }
    func tile(_ u: Int) {
        let q = at(u)
        for a in [-0.01, 0.01] { for c in [-0.0135, 0.0135] { tiles.insert(cellTile(lat: q.lat + a, lon: q.lon + c, zoom: 10)) } }
    }
    /// A junction counts with all its legs: the cells its other roads lead to are kept too.
    var seen = [Bool](repeating: false, count: g.n)
    func mark(_ u: Int) {
        if seen[u] { return }
        seen[u] = true
        tile(u)
        for e in Int(g.u32(first + 4 * u))..<Int(g.u32(first + 4 * u + 4)) { tile(Int(g.u32(edges + 32 * e))) }
        for i in Int(g.u32(revFirst + 4 * u))..<Int(g.u32(revFirst + 4 * u + 4)) { tile(Int(g.u32(rev + 8 * i))) }
    }
    while !h.a.isEmpty {
        let x = h.pop(), t = x >> 32, v = Int(x & 0xFFFF_FFFF)
        if t > UInt64(b[v]) { continue }
        for i in Int(g.u32(revFirst + 4 * v))..<Int(g.u32(revFirst + 4 * v + 4)) {
            let u = Int(g.u32(rev + 8 * i)), e = Int(g.u32(rev + 8 * i + 4)), nt = t + weight(e, town(u))
            guard f[u] != .max, nt + UInt64(f[u]) <= most else { continue }
            count += 1; mark(u); mark(v)
            if nt < UInt64(b[u]) { b[u] = UInt32(nt); h.push(nt << 32 | UInt64(u)) }
        }
    }
    return (tiles, Double(least) / 1000, count)
}
