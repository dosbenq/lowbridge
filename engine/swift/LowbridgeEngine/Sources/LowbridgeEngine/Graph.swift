// Memory-mapped reader for the `.graph` format (docs/interfaces/graph.md, v1.x).
import Foundation

public let NONE: UInt32 = 0xFFFF_FFFF

public enum GraphError: Error, Equatable {
    case io(String), badMagic, badVersion(UInt16), truncated, missingSection(UInt32)
    case badSection(UInt32, String), crcMismatch(UInt32)
}

/// Edge flag bits (graph.md, "Edge flags").
public enum EdgeFlag {
    public static let reversedShape: UInt16 = 1 << 0, link: UInt16 = 1 << 1, roundabout: UInt16 = 1 << 2
    public static let toll: UInt16 = 1 << 3, ferry: UInt16 = 1 << 4
}

public final class Graph {
    public let nodeCount: Int, edgeCount: Int
    public let metadata: [String: Any]
    public let versionMinor: UInt16
    private let base: UnsafeRawPointer, mapLen: Int
    private let release: () -> Void  // unmaps (or frees) the bytes
    let sec: [UInt32: (off: Int, len: Int)]
    private let offs: [Int]  // section offset by id, for field access
    private let hasSigns: Bool  // LABEL_SIGNS present and parallel to LABELS (graph v1.1)
    // Hot-path copies (compact, cache friendly): forward CSR targets/weights, source per edge,
    // reverse CSR as (edge id, source, weight).
    let fwdFirst: [UInt32], tgt: [UInt32], wt: [UInt32], src: [UInt32]
    let revFirst: [UInt32], revEdge: [UInt32], revSrc: [UInt32], revW: [UInt32]
    // Turn restrictions: pair (a,b) -> [(restriction, position of a)].
    let restrPairs: [UInt64: [(r: Int, i: Int)]]
    // Junctions where some banned pair turns ("restricted nodes"). The search keeps one state per
    // incoming edge (inSlot) / outgoing edge (outSlot) there, and one state per node elsewhere.
    let restricted: [Bool], inSlot: [UInt32], outSlot: [UInt32], slotCount: Int
    public let restrictionStats: (total: Int, viaWay: Int, hgvOnly: Int, conditional: Int)

    static let required: [UInt32: Int] = [1: 8, 2: 2, 3: 4, 4: 32, 5: 4, 6: 8, 7: 32, 8: 16, 9: 2,
                                          10: 8, 11: 24, 12: 84, 13: 12, 14: 4, 15: 0, 16: 8, 18: 0]
    static let optional: [UInt32: Int] = [17: 8, 19: 8, 20: 12, 22: 1, 23: 1, 24: 4]
    // NODE_OSM_IDS, LABEL_SIGNS (v1.1), FEATURES (v1.2), CURVATURE, GRADIENT, GRADIENT_INDEX (v1.3)

    public convenience init(path: String, verifyCRC: Bool = false) throws {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw GraphError.io("cannot open \(path)") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= 32 else { throw GraphError.truncated }
        let len = Int(st.st_size)
        guard let p = mmap(nil, len, PROT_READ, MAP_PRIVATE, fd, 0), p != MAP_FAILED else {
            throw GraphError.io("mmap failed")
        }
        try self.init(base: UnsafeRawPointer(p), length: len, verifyCRC: verifyCRC, release: { munmap(p, len) })
    }

    /// A graph over bytes in memory that are laid out as a `.graph` file (WW-7: the join of fetched cells writes one). `release` runs when
    /// the graph is deallocated, or at once if the bytes are not a valid graph; it must free `base`.
    public init(base: UnsafeRawPointer, length: Int, verifyCRC: Bool = false, release: @escaping () -> Void) throws {
        guard length >= 32 else { release(); throw GraphError.truncated }
        mapLen = length
        self.base = base
        self.release = release
        var sec: [UInt32: (off: Int, len: Int)] = [:]
        func u16(_ o: Int) -> UInt16 { base.loadUnaligned(fromByteOffset: o, as: UInt16.self) }
        func u32(_ o: Int) -> UInt32 { base.loadUnaligned(fromByteOffset: o, as: UInt32.self) }
        func u64(_ o: Int) -> UInt64 { base.loadUnaligned(fromByteOffset: o, as: UInt64.self) }
        guard u32(0) == 0x5247_424C else { release(); throw GraphError.badMagic }  // "LBGR"
        let major = u16(4)
        guard major == 1 else { release(); throw GraphError.badVersion(major) }
        let count = Int(u32(8))
        versionMinor = u16(6)
        nodeCount = Int(u32(12)); edgeCount = Int(u32(16))
        guard u64(24) == UInt64(mapLen), 32 + 32 * count <= mapLen else { release(); throw GraphError.truncated }
        let n = nodeCount, m = edgeCount
        let expected: [UInt32: Int] = [1: n, 2: n, 3: n + 1, 4: m, 5: n + 1, 6: m, 16: m]
        do {
            for k in 0..<count {
                let e = 32 + 32 * k
                let id = u32(e), rs = Int(u32(e + 4)), off = Int(u64(e + 8)), len = Int(u64(e + 16))
                guard let want = Graph.required[id] ?? Graph.optional[id] else { continue }  // unknown: ignore
                guard rs == want, off % 16 == 0, off + len <= mapLen, want == 0 || len % want == 0 else {
                    throw GraphError.badSection(id, "layout")
                }
                if let c = expected[id], len != c * want { throw GraphError.badSection(id, "count") }
                if verifyCRC, crc32(UnsafeRawBufferPointer(start: base + off, count: len)) != u32(e + 24) {
                    throw GraphError.crcMismatch(id)
                }
                sec[id] = (off, len)
            }
            for id in Graph.required.keys where sec[id] == nil { throw GraphError.missingSection(id) }
        } catch { release(); throw error }
        let s = sec
        self.sec = sec
        offs = (0...24).map { sec[UInt32($0)]?.off ?? 0 }
        hasSigns = sec[19].map { $0.len / 8 == sec[8]!.len / 16 } ?? false
        func arr(_ id: UInt32, _ count: Int, stride: Int = 4, at f: Int = 0) -> [UInt32] {
            let o = s[id]!.off
            return (0..<count).map { base.loadUnaligned(fromByteOffset: o + $0 * stride + f, as: UInt32.self) }
        }
        fwdFirst = arr(3, n + 1); revFirst = arr(5, n + 1)
        let tgtA = arr(4, m, stride: 32), wtA = arr(4, m, stride: 32, at: 4)
        tgt = tgtA; wt = wtA
        guard tgtA.allSatisfy({ Int($0) < n }), fwdFirst.last == UInt32(m), revFirst.last == UInt32(m) else {
            release(); throw GraphError.badSection(4, "edge target or CSR offset out of range")
        }
        revEdge = arr(6, m, stride: 8, at: 4); revSrc = arr(6, m, stride: 8)
        let w = wtA; revW = revEdge.map { w[Int($0)] }
        var src = [UInt32](repeating: 0, count: m)
        for u in 0..<n { for k in Int(fwdFirst[u])..<Int(fwdFirst[u + 1]) { src[k] = UInt32(u) } }
        self.src = src
        let md = s[18]!
        metadata = (try? JSONSerialization.jsonObject(with: Data(bytes: base + md.off, count: md.len))) as? [String: Any] ?? [:]
        // Turn restriction index.
        let tr = s[13]!, re = s[14]!.off
        var pairs: [UInt64: [(r: Int, i: Int)]] = [:]
        var isR = [Bool](repeating: false, count: n)
        var viaWay = 0, hgv = 0, cond = 0
        for r in 0..<(tr.len / 12) {
            let o = tr.off + 12 * r
            let first = Int(u32(o)), c = Int(base.load(fromByteOffset: o + 4, as: UInt8.self))
            if c >= 3 { viaWay += 1 }
            if base.load(fromByteOffset: o + 5, as: UInt8.self) == 1 { hgv += 1 }
            if u32(o + 8) != NONE { cond += 1 }
            for i in 0..<(c - 1) {
                let a = UInt64(u32(re + 4 * (first + i))), b = UInt64(u32(re + 4 * (first + i + 1)))
                pairs[a << 32 | b, default: []].append((r, i))
                isR[Int(tgtA[Int(a)])] = true
            }
        }
        restrPairs = pairs; restricted = isR
        var ins = [UInt32](repeating: NONE, count: m), outs = ins, ni: UInt32 = 0, no: UInt32 = 0
        for e in 0..<m {
            if isR[Int(tgtA[e])] { ins[e] = ni; ni += 1 }
            if isR[Int(src[e])] { outs[e] = no; no += 1 }
        }
        inSlot = ins; outSlot = outs; slotCount = Int(max(ni, no))
        restrictionStats = (tr.len / 12, viaWay, hgv, cond)
    }

    deinit { release() }
    /// Start of the NODES section (8 bytes per node: lat_e7, lon_e7), for tight loops.
    var nodeBase: UnsafeRawPointer { base + offs[1] }
    /// Start of the EDGES section (32 bytes per edge).
    var edgeBase: UnsafeRawPointer { base + offs[4] }

    // MARK: field access
    @inline(__always) func rec(_ id: UInt32, _ i: Int, _ size: Int, _ f: Int) -> Int { offs[Int(id)] + i * size + f }
    @inline(__always) func ld<T>(_ o: Int, _: T.Type) -> T { base.loadUnaligned(fromByteOffset: o, as: T.self) }

    public func coord(node: Int) -> (lat: Double, lon: Double) { point(rec(1, node, 8, 0)) }
    func point(_ o: Int) -> (lat: Double, lon: Double) {
        (Double(ld(o, Int32.self)) * 1e-7, Double(ld(o + 4, Int32.self)) * 1e-7)
    }
    public func lengthM(_ e: Int) -> Double { Double(ld(rec(4, e, 32, 8), UInt32.self)) / 10 }
    public func flags(_ e: Int) -> UInt16 { ld(rec(4, e, 32, 26), UInt16.self) }
    public func roadClass(_ e: Int) -> UInt8 { ld(rec(4, e, 32, 28), UInt8.self) }
    public func wayId(_ e: Int) -> UInt64 { ld(rec(16, e, 8, 0), UInt64.self) }
    public func source(_ e: Int) -> Int { Int(src[e]) }
    public func target(_ e: Int) -> Int { Int(tgt[e]) }
    public func weightMs(_ e: Int) -> UInt32 { wt[e] }
    public func outEdges(_ u: Int) -> Range<Int> { Int(fwdFirst[u])..<Int(fwdFirst[u + 1]) }

    /// Full polyline of edge e: source node, shape points (reversed if flagged), target node.
    public func shape(_ e: Int) -> [(lat: Double, lon: Double)] {
        var pts: [(lat: Double, lon: Double)] = []
        let first = ld(rec(4, e, 32, 12), UInt32.self)
        pts.reserveCapacity(first == NONE ? 2 : Int(ld(rec(4, e, 32, 24), UInt16.self)) + 2)
        walk(e) { pts.append(($0, $1)) }
        return pts
    }

    /// The points of `shape(e)`, in travel order, without building the array: snapping, matching and the indexes read
    /// hundreds of thousands of edges, and an array each is most of their time.
    @inline(__always) func walk(_ e: Int, _ body: (_ lat: Double, _ lon: Double) -> Void) {
        let o = rec(4, e, 32, 0), first = ld(o + 12, UInt32.self), cnt = first == NONE ? 0 : Int(ld(o + 24, UInt16.self))
        let a = coord(node: Int(src[e]))
        body(a.lat, a.lon)
        if cnt > 0 {
            let back = ld(o + 26, UInt16.self) & EdgeFlag.reversedShape != 0
            for i in 0..<cnt { let p = point(rec(10, Int(first) + (back ? cnt - 1 - i : i), 8, 0)); body(p.lat, p.lon) }
        }
        let b = coord(node: Int(tgt[e]))
        body(b.lat, b.lon)
    }

    /// Visit both end nodes and the shape points of e (storage order, no allocation).
    func forEachPoint(_ e: Int, _ body: (Double, Double) -> Void) {
        let o = rec(4, e, 32, 0), first = ld(o + 12, UInt32.self), cnt = Int(ld(o + 24, UInt16.self))
        let a = coord(node: Int(src[e])), b = coord(node: Int(tgt[e]))
        body(a.lat, a.lon); body(b.lat, b.lon)
        if first != NONE { for i in 0..<cnt { let p = point(rec(10, Int(first) + i, 8, 0)); body(p.lat, p.lon) } }
    }

    public func string(_ off: UInt32) -> String {
        let o = offs[15] + Int(off)
        let len = Int(ld(o, UInt16.self))
        return String(decoding: UnsafeRawBufferPointer(start: base + o + 2, count: len), as: UTF8.self)
    }
    /// (name, ref, destination, exit_ref) of edge e.
    public func label(_ e: Int) -> (name: String, ref: String, destination: String, exitRef: String) {
        let l = Int(ld(rec(4, e, 32, 20), UInt32.self))
        let o = rec(8, l, 16, 0)
        return (string(ld(o, UInt32.self)), string(ld(o + 4, UInt32.self)),
                string(ld(o + 8, UInt32.self)), string(ld(o + 12, UInt32.self)))
    }
    /// (destination:ref, destination:street) of edge e; empty on graphs before v1.1.
    public func signs(_ e: Int) -> (ref: String, street: String) {
        guard hasSigns else { return ("", "") }
        let o = rec(19, Int(ld(rec(4, e, 32, 20), UInt32.self)), 8, 0)
        return (string(ld(o, UInt32.self)), string(ld(o + 4, UInt32.self)))
    }
    /// Turn-lane masks of edge e, left to right (graph.md `LANES`); empty when not tagged.
    public func turnLanes(_ e: Int) -> [UInt16] {
        let a = rec(7, Int(ld(rec(4, e, 32, 16), UInt32.self)), 32, 0)
        let n = Int(ld(a + 15, UInt8.self)), first = ld(a + 16, UInt32.self)
        return first == NONE ? [] : (0..<n).map { ld(rec(9, Int(first) + $0, 2, 0), UInt16.self) }
    }
    /// Edge sequence of turn restriction r.
    public func restriction(_ r: Int) -> (edges: [UInt32], hgvOnly: Bool) {
        let o = rec(13, r, 12, 0)
        let first = Int(ld(o, UInt32.self)), c = Int(ld(o + 4, UInt8.self))
        return ((0..<c).map { ld(rec(14, first + $0, 4, 0), UInt32.self) }, ld(o + 5, UInt8.self) == 1)
    }

    /// Posted maxspeed of edge e as tagged (flag bit 7), in mph or km/h. The unit is flag bit 11 from v1.2,
    /// before that the country's convention (METADATA.country).
    public func maxspeed(_ e: Int) -> (value: Int, mph: Bool)? {
        guard flags(e) & 0x80 != 0 else { return nil }
        let kmh = Double(ld(rec(4, e, 32, 29), UInt8.self))
        return mph(flags(e) & 0x800 != 0) ? (Int((kmh / 1.609344).rounded()), true) : (Int(kmh), false)
    }
    /// Unit of a maxspeed value: the file's bit from v1.2, else mph in the countries whose bare numbers are mph.
    func mph(_ bit: Bool) -> Bool {
        versionMinor >= 2 ? bit : ["US", "GB", "LR", "MM"].contains(metadata["country"] as? String ?? "US")
    }
    /// CONDITIONALS records of edge e (indices).
    func conditionals(_ e: Int) -> Range<Int> {
        guard flags(e) & 0x200 != 0 else { return 0..<0 }
        let a = rec(7, Int(ld(rec(4, e, 32, 16), UInt32.self)), 32, 0), first = Int(ld(a + 20, UInt32.self))
        return first..<(first + Int(ld(a + 24, UInt16.self)))
    }
    /// FEATURES records of edge e (graph.md v1.2), in order along the edge; empty before v1.2.
    public func features(_ e: Int) -> [(frac: Double, type: UInt8, dir: UInt8, detail: String)] {
        guard let s = sec[20] else { return [] }
        var lo = 0, hi = s.len / 12
        while lo < hi { let mid = (lo + hi) / 2; if Int(ld(s.off + 12 * mid, UInt32.self)) < e { lo = mid + 1 } else { hi = mid } }
        var out: [(Double, UInt8, UInt8, String)] = []
        while lo < s.len / 12, Int(ld(s.off + 12 * lo, UInt32.self)) == e {
            let o = s.off + 12 * lo
            out.append((Double(ld(o + 8, UInt16.self)) / 65535, ld(o + 10, UInt8.self), ld(o + 11, UInt8.self), string(ld(o + 4, UInt32.self))))
            lo += 1
        }
        return out
    }

    /// Curvature (1/m, positive = curving right of travel, 0 = straighter than a 1000 m radius) at each shape point of
    /// edge e in travel order (graph.md v1.3). Empty when the edge has no shape points or the file predates 1.3.
    public func curvature(_ e: Int) -> [Double] {
        guard sec[22] != nil else { return [] }
        let first = ld(rec(4, e, 32, 12), UInt32.self), cnt = Int(ld(rec(4, e, 32, 24), UInt16.self))
        guard first != NONE, cnt > 0 else { return [] }
        let back = flags(e) & EdgeFlag.reversedShape != 0
        var k = (0..<cnt).map { i -> Double in
            let q = Int(ld(rec(22, Int(first) + i, 1, 0), Int8.self))
            return q == 0 ? 0 : Double(q.signum()) * 0.001 * pow(100.0, Double(abs(q) - 1) / 126)
        }
        if back { k = k.reversed().map { -$0 } }
        return k
    }

    /// Gradient in percent (positive = uphill in travel direction) of each 50 m step of edge e, nil where unknown;
    /// the last step may be shorter. Returns nil when the file has no elevation data (graph.md v1.3).
    public func gradient(_ e: Int) -> [Double?]? {
        guard let g = sec[23], let ix = sec[24] else { return nil }
        let steps = { (i: Int) in max(1, (Int(self.ld(self.rec(4, i, 32, 8), UInt32.self)) + 499) / 500) }
        var o = Int(ld(ix.off + 4 * (e / 64), UInt32.self))
        for i in (e / 64 * 64)..<e { o += steps(i) }
        return (0..<steps(e)).map { j in
            let q = ld(g.off + o + j, Int8.self)
            return q == -128 ? nil : Double(q) * 0.5
        }
    }

    /// Twin of e: the edge on the same road piece in the opposite direction, if any.
    public func twin(_ e: Int) -> Int? {
        let geom = ld(rec(4, e, 32, 12), UInt32.self)
        return outEdges(target(e)).first {
            target($0) == source(e) && ld(rec(4, $0, 32, 12), UInt32.self) == geom && lengthM($0) == lengthM(e)
        }
    }
}

/// CRC-32 (IEEE, as zlib).
public func crc32(_ buf: UnsafeRawBufferPointer) -> UInt32 {
    var table = [UInt32](repeating: 0, count: 256)
    for i in 0..<256 {
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        table[i] = c
    }
    var c: UInt32 = 0xFFFF_FFFF
    for b in buf { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    return c ^ 0xFFFF_FFFF
}
