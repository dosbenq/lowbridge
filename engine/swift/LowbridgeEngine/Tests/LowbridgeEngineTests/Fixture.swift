// Tiny writer for graph.md v1 files, for tests only.
import Foundation
@testable import LowbridgeEngine

struct FxEdge {
    var u: Int, v: Int, w: UInt32
    var lenDm: UInt32 = 1000, flags: UInt16 = 0, roadClass: UInt8 = 6, name = "", ref = ""
    var shape: [(Double, Double)] = []  // interior points, in travel order
    var storeReversed = false           // store shape reversed and set flag bit 0
    var shareWith: Int? = nil           // reuse the stored shape of this edge (two-way road)
    var attr: UInt32 = 0                // index into Fixture.attrs
    var dest = "", destRef = "", exitRef = ""  // LABELS destination / exit_ref, LABEL_SIGNS destination_ref
    var way: UInt64 = 0                 // EDGE_WAY_IDS
    var speedKmh: UInt8 = 40
}

struct Fixture {
    var nodes: [(Double, Double)] = []  // (lat, lon)
    var edges: [FxEdge] = []
    var restrictions: [[Int]] = []      // sequences of indices into `edges`
    var hgvOnly: Set<Int> = [], exceptHgv: Set<Int> = []  // restriction indices
    var signals: Set<Int> = []          // nodes with highway=traffic_signals
    var restrCond: [Int: UInt32] = [:]  // restriction index -> CONDITIONALS record
    var attrs: [Data] = [Data(count: 32)], conds: [Data] = [], weekMasks: [Data] = []
    var lanes: [UInt16] = []            // LANES section
    var rawEdges: Data? = nil           // replaces the EDGES section verbatim
    var magic = "LBGR", major: UInt16 = 1, minor: UInt16 = 0
    var features: [(edge: Int, frac: Double, type: UInt8, dir: UInt8, detail: String)] = []  // FEATURES (v1.2), edge = index into `edges`
    var curvature: [Int8] = [], gradient: [Int8] = []  // CURVATURE (per GEOMETRY record) and GRADIENT (graph v1.3; steps in file edge order)
    var osmNodes: [UInt64] = []         // NODE_OSM_IDS (section 17), one per node; empty: no section
    var country = "US"
    var signs = false                   // write LABEL_SIGNS (graph v1.1)
    var dropSection: UInt32? = nil
    var corruptCRC = false
    var bbox = [-180.0, -90.0, 180.0, 90.0]

    @discardableResult mutating func edge(_ u: Int, _ v: Int, _ w: UInt32, name: String = "", flags: UInt16 = 0, roadClass: UInt8 = 6) -> Int {
        edges.append(FxEdge(u: u, v: v, w: w, lenDm: w, flags: flags, roadClass: roadClass, name: name)); return edges.count - 1
    }
    /// Two-way road: two edges sharing one stored shape.
    @discardableResult mutating func road(_ u: Int, _ v: Int, _ w: UInt32, name: String = "", shape: [(Double, Double)] = []) -> (Int, Int) {
        let a = FxEdge(u: u, v: v, w: w, lenDm: w, name: name, shape: shape)
        let b = FxEdge(u: v, v: u, w: w, lenDm: w, name: name, shape: shape.reversed(), storeReversed: !shape.isEmpty, shareWith: edges.count)
        edges.append(a); edges.append(b); return (edges.count - 2, edges.count - 1)
    }

    /// Edge ids in the file (CSR order: stable sort by source).
    var ids: [Int] {
        let order = edges.indices.sorted { (edges[$0].u, $0) < (edges[$1].u, $1) }
        var id = [Int](repeating: 0, count: edges.count)
        for (k, i) in order.enumerated() { id[i] = k }
        return id
    }

    func write(_ path: String) throws {
        let n = nodes.count, order = edges.indices.sorted { (edges[$0].u, $0) < (edges[$1].u, $1) }, id = ids
        func le<T: FixedWidthInteger>(_ x: T) -> Data { withUnsafeBytes(of: x.littleEndian) { Data($0) } }
        var strings = le(UInt16(0)), strOff: [String: UInt32] = ["": 0]
        func str(_ s: String) -> UInt32 {
            if let o = strOff[s] { return o }
            let o = UInt32(strings.count); strOff[s] = o
            strings += le(UInt16(s.utf8.count)) + Data(s.utf8); return o
        }
        var labels = Data(count: 16), signsD = Data(count: 8), geometry = Data(), edgesD = Data(), first = [UInt32](repeating: 0, count: n + 1)
        func pt(_ p: (Double, Double)) -> Data { le(Int32((p.0 * 1e7).rounded())) + le(Int32((p.1 * 1e7).rounded())) }
        var geom = [UInt32](repeating: NONE, count: edges.count)
        for (i, e) in edges.enumerated() where !e.shape.isEmpty && e.shareWith == nil {
            geom[i] = UInt32(geometry.count / 8)
            for p in (e.storeReversed ? e.shape.reversed() : e.shape) { geometry += pt(p) }
        }
        for (i, e) in edges.enumerated() { if let o = e.shareWith { geom[i] = geom[o] } }
        for i in order {
            let e = edges[i]
            first[e.u + 1] += 1
            let g = geom[i]
            var label: UInt32 = 0
            if !(e.name + e.ref + e.dest + e.destRef + e.exitRef).isEmpty {
                label = UInt32(labels.count / 16)
                labels += le(str(e.name)) + le(str(e.ref)) + le(str(e.dest)) + le(str(e.exitRef))
                signsD += le(str(e.destRef)) + le(UInt32(0))
            }
            edgesD += le(UInt32(e.v)) + le(e.w) + le(e.lenDm) + le(g) + le(e.attr) + le(label)
            edgesD += le(UInt16(e.shape.count)) + le(e.flags | (e.storeReversed ? 1 : 0)) + Data([e.roadClass, e.speedKmh]) + le(UInt16(0))
        }
        for u in 0..<n { first[u + 1] += first[u] }
        var revFirst = [UInt32](repeating: 0, count: n + 1), rev = Data()
        for e in edges { revFirst[e.v + 1] += 1 }
        for u in 0..<n { revFirst[u + 1] += revFirst[u] }
        for v in 0..<n { for i in order where edges[i].v == v { rev += le(UInt32(edges[i].u)) + le(UInt32(id[i])) } }
        var tr = Data(), re = Data()
        for (k, r) in restrictions.enumerated().sorted(by: { id[$0.1[0]] < id[$1.1[0]] }) {
            tr += le(UInt32(re.count / 4)) + Data([UInt8(r.count), hgvOnly.contains(k) ? 1 : 0]) + le(exceptHgv.contains(k) ? UInt16(1) : 0) + le(restrCond[k] ?? NONE)
            for i in r { re += le(UInt32(id[i])) }
        }
        let meta = try JSONSerialization.data(withJSONObject: [
            "format": "lowbridge-graph", "version": "1.0", "region": "test", "osm_timestamp": "2026-12-14T00:00:00Z",
            "built_at": "2026-12-14T00:00:00Z", "bbox": bbox, "timezones": ["America/New_York"], "country": country])
        let featD = features.sorted { (id[$0.edge], $0.frac) < (id[$1.edge], $1.frac) }.reduce(Data()) {
            $0 + le(UInt32(id[$1.edge])) + le(str($1.detail)) + le(UInt16(($1.frac * 65535).rounded())) + Data([$1.type, $1.dir])
        }
        var secs: [(UInt32, UInt32, Data)] = [
            (1, 8, nodes.reduce(Data()) { $0 + pt($1) }), (2, 2, (0..<n).reduce(Data()) { $0 + le(UInt16(signals.contains($1) ? 1 : 0)) }),
            (3, 4, first.reduce(Data()) { $0 + le($1) }), (4, 32, rawEdges ?? edgesD),
            (5, 4, revFirst.reduce(Data()) { $0 + le($1) }), (6, 8, rev), (7, 32, attrs.reduce(Data(), +)), (8, 16, labels),
            (9, 2, lanes.reduce(Data()) { $0 + le($1) }), (10, 8, geometry), (11, 24, conds.reduce(Data(), +)), (12, 84, weekMasks.reduce(Data(), +)), (13, 12, tr), (14, 4, re),
            (15, 0, strings), (16, 8, order.reduce(Data()) { $0 + le(edges[$1].way) }), (18, 0, meta), (99, 4, Data(count: 4))]
        if !osmNodes.isEmpty { secs.append((17, 8, osmNodes.reduce(Data()) { $0 + le($1) })) }
        if signs { secs.append((19, 8, signsD)) }
        if !features.isEmpty { secs.append((20, 12, featD)) }
        if !curvature.isEmpty { secs.append((22, 1, Data(curvature.map { UInt8(bitPattern: $0) }))) }
        if !gradient.isEmpty {
            var idx = Data(), total = 0
            for (k, i) in order.enumerated() {
                if k % 64 == 0 { idx += le(UInt32(total)) }
                total += max(1, (Int(edges[i].lenDm) + 499) / 500)
            }
            secs.append((23, 1, Data(gradient.map { UInt8(bitPattern: $0) }))); secs.append((24, 4, idx))
        }
        secs.removeAll { $0.0 == dropSection }
        var body = Data(), table = Data()
        var off = 32 + 32 * secs.count
        off = (off + 15) / 16 * 16
        for (sid, rs, d) in secs {
            let crc = d.withUnsafeBytes { crc32($0) } ^ (corruptCRC ? 1 : 0)
            table += le(sid) + le(rs) + le(UInt64(off)) + le(UInt64(d.count)) + le(crc) + le(UInt32(0))
            let padded = (d.count + 15) / 16 * 16
            body += d + Data(count: padded - d.count); off += padded
        }
        let headerLen = (32 + 32 * secs.count + 15) / 16 * 16
        var file = Data(magic.utf8) + le(major) + le(minor) + le(UInt32(secs.count)) + le(UInt32(n))
        file += le(UInt32(rawEdges.map { $0.count / 32 } ?? edges.count)) + le(UInt32(0)) + le(UInt64(headerLen + body.count))
        file += table + Data(count: headerLen - 32 - table.count) + body
        try file.write(to: URL(fileURLWithPath: path))
    }
}

func tmpPath(_ name: String) -> String {
    NSTemporaryDirectory() + "lb011-\(name)-\(UUID().uuidString).graph"
}

// MARK: record builders for restriction tests
func le<T: FixedWidthInteger>(_ x: T) -> Data { withUnsafeBytes(of: x.littleEndian) { Data($0) } }

/// EDGE_ATTRS record: limits in cm / 10 kg, access bits, and a run of CONDITIONALS records.
func attrRecord(height: UInt16 = 0, weight: UInt16 = 0, weightHgv: UInt16 = 0, access: UInt16 = 0, condFirst: UInt32 = NONE, condCount: UInt16 = 0, lanes: UInt8? = nil,
                turnLanes: (first: UInt32, count: UInt8)? = nil, bothWays: UInt8 = 0) -> Data {
    var d = Data()
    for x in [height, 0, 0, weight, weightHgv, 0, access] { d += le(x) }
    d += Data([lanes ?? turnLanes?.count ?? 0, turnLanes?.count ?? 0]) + le(turnLanes?.first ?? NONE) + le(condFirst) + le(condCount) + Data([bothWays]) + Data(count: 5)
    return d
}

/// CONDITIONALS record (graph.md): key 0 access ... 5 maxheight; value units follow the key.
func condRecord(key: UInt8 = 0, vehicleCond: UInt8 = 0, parse: UInt8 = 0, value: UInt32 = 0, threshold: UInt32 = 0, weekMask: UInt32 = NONE) -> Data {
    var d = Data([key, vehicleCond, parse, 0])
    for x in [value, threshold, weekMask, 0, 0] { d += le(x) }
    return d
}

/// WEEK_MASKS record with the quarter-hours [from, to) set on Monday...Friday (days 0-4).
func weekdayMask(_ from: Int, _ to: Int) -> Data {
    var d = Data(count: 84)
    for day in 0..<5 { for q in from..<to { let i = day * 96 + q; d[i / 8] |= 1 << UInt8(i % 8) } }
    return d
}
