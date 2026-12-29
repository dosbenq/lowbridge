// Join graph cells into one in-memory graph the engine already understands: the cells are written out as a `.graph` (graph.md v1.4)
// and opened with `Graph`, so search, maneuvers, lanes, signs and the horizon code do not change (docs/interfaces/graph_cells.md).
import Foundation

public struct JoinStats {
    public var cells = 0, nodes = 0, edges = 0
    /// Nodes below this id lie in a loaded local cell; the others are known from highway-level cells only, without their smaller roads.
    public var localNodes = 0
    /// Border edges whose target cell is not loaded (the edge is left out), and edges of highway-level cells left out because a loaded
    /// local cell holds the same edge.
    public var droppedBorder = 0, skippedDuplicates = 0
    /// Turn restrictions kept, restrictions with an edge in a cell that is not loaded ("unknown", not absent), and restrictions whose cells
    /// are loaded but whose edges were not all found (should be 0).
    public var restrictions = 0, unknownRestrictions = 0, unresolvedRestrictions = 0
    public var seconds = 0.0, graphBytes = 0
    /// Border edges of loaded local cells that lead to a local cell which is not loaded: the node they leave from (a node of the
    /// joined graph) and that cell's tile. This is what a search can "pop" and ask for.
    public var frontier: [(node: UInt32, tile: CellTile)] = []
    /// The same for the highway-level cells that were joined: border edges that lead to a highway-level cell which is not loaded.
    public var hwFrontier: [(node: UInt32, tile: CellTile)] = []
    /// For the engine of the joined graph (`Engine.partlyLoaded`): every engine made from a join needs it.
    var partlyLoaded: PartlyLoaded {
        PartlyLoaded(localNodes: localNodes, frontier: Set(frontier.map { Int($0.node) }), cut: cutNodes, tiles: localTiles, zoom: localZoom)
    }
    var localTiles: Set<CellTile> = [], localZoom = 0
    /// One flag per node: a road of it was left out by the filter (CellThin.swift). Empty for a join without one.
    var cutNodes: [Bool] = []
}

/// The arrays of one cell, decoded.
struct CellArrays {
    var osm: [UInt64], latlon: [Int32], nflags: [UInt16], first: [UInt32], tgt: [UInt32], w: [UInt32], len: [UInt32]
    var eflags: [UInt16], rc: [UInt8], sp: [UInt8], way: [UInt64], kord: [UInt8], gf: [UInt32], gc: [UInt16], attr: [UInt32], label: [UInt32]
    /// Some of the cell's roads were left out (CellThin.swift).
    var thinned = false
    /// One flag per node: `thin` left out a road of it. Empty when it left out none.
    var cut: [Bool] = []
    var bEdge: [UInt32], bOsm: [UInt64], bCell: [UInt32], geom: [Int32], attrs: [UInt32], lanes: [UInt16], conds: [UInt8], weeks: [UInt8]
    var labels: [UInt32], signs: [UInt32], strings: [UInt8], feat: [UInt8], trMeta: [UInt32], trKeys: [UInt64], trCell: [UInt32]

    init(_ c: CellFile) throws {
        osm = try c.array("n_osm", as: UInt64.self); latlon = try c.array("n_latlon", as: Int32.self); nflags = try c.array("n_flags", as: UInt16.self)
        first = try c.array("first_out", as: UInt32.self); tgt = try c.array("e_tgt", as: UInt32.self)
        w = try c.array("e_w", as: UInt32.self); len = try c.array("e_len", as: UInt32.self); eflags = try c.array("e_flags", as: UInt16.self)
        rc = try c.array("e_rc", as: UInt8.self); sp = try c.array("e_sp", as: UInt8.self); way = try c.array("e_way", as: UInt64.self)
        kord = try c.array("e_kord", as: UInt8.self); gf = try c.array("e_gf", as: UInt32.self); gc = try c.array("e_gc", as: UInt16.self)
        attr = try c.array("e_attr", as: UInt32.self); label = try c.array("e_label", as: UInt32.self)
        bEdge = try c.array("b_edge", as: UInt32.self); bOsm = try c.array("b_osm", as: UInt64.self)
        bCell = try c.array("b_cell", as: UInt32.self)
        geom = try c.array("geom", as: Int32.self); attrs = try c.array("attrs", as: UInt32.self); lanes = try c.array("lanes", as: UInt16.self)
        conds = try c.bytes("conds"); weeks = try c.bytes("weeks"); labels = try c.array("labels", as: UInt32.self)
        signs = try c.array("signs", as: UInt32.self); strings = try c.bytes("strings"); feat = try c.bytes("feat")
        trMeta = try c.array("tr_meta", as: UInt32.self); trKeys = try c.array("tr_keys", as: UInt64.self); trCell = try c.array("tr_cell", as: UInt32.self)
        let ne = c.edgeCount, nn = c.nodeCount
        guard osm.count == nn, latlon.count == 2 * nn, nflags.count == nn, first.count == nn + 1, tgt.count == ne, w.count == ne, len.count == ne,
              eflags.count == ne, rc.count == ne, sp.count == ne, way.count == ne, kord.count == ne, gf.count == ne, gc.count == ne,
              attr.count == ne, label.count == ne, Int(first[nn]) == ne, labels.count == 2 * signs.count, labels.count % 4 == 0,
              attrs.count % 8 == 0, conds.count % 24 == 0, weeks.count % 84 == 0, feat.count % 12 == 0,
              trKeys.count == 4 * trCell.count, bOsm.count == bEdge.count, bCell.count == bEdge.count, trMeta.count % 4 == 0 else { throw CellError.corrupt("array lengths of \(c.level)/\(c.x)/\(c.y)") }
        for a in attr where Int(a) >= attrs.count / 8 { throw CellError.corrupt("attr row") }
        for l in label where Int(l) >= labels.count / 4 { throw CellError.corrupt("label row") }
    }
}

/// Little-endian writer into a fixed buffer.
private struct Out {
    let p: UnsafeMutableRawPointer
    @inline(__always) func put<T>(_ v: T, _ at: Int) { p.storeBytes(of: v, toByteOffset: at, as: T.self) }
}

public enum CellJoin {
    static let fnvOffset: UInt64 = 0xcbf2_9ce4_8422_2325, fnvPrime: UInt64 = 0x100_0000_01b3

    /// Join the cells into a graph. Local cells are read first; a cell of another level adds the nodes and edges that no loaded local cell
    /// has. The first cell gives the country; `meta.timezones` is the union of the cells' zones, and every conditional keeps the zone of
    /// the cell it came from (cells of one set can differ in it, and a time-limited rule is read in the local time of its zone).
    /// `scratch`: a folder to write the joined graph to, so that it is memory-mapped like a downloaded region's graph instead of held in
    /// memory (the file is unlinked at once). nil: the graph is built in memory.
    public static func join(_ cells: [CellFile], scratch: URL? = nil) throws -> (graph: Graph, stats: JoinStats) {
        try join(cells, scratch: scratch, filter: nil)
    }

    /// `filter`: leave out the roads it does not keep, cell by cell as they are decoded (long trips, CellThin.swift).
    static func join(_ cells: [CellFile], scratch: URL?, filter: RoadFilter?) throws -> (graph: Graph, stats: JoinStats) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        var st = JoinStats()
        let ordered = cells.filter { $0.level == "local" }.sorted { ($0.x, $0.y) < ($1.x, $1.y) } + cells.filter { $0.level != "local" }
        guard let first = ordered.first else { throw CellError.corrupt("no cells to join") }
        st.cells = ordered.count
        var A = try parallelMap(ordered.count) { i in
            var a = try CellArrays(ordered[i])
            if let f = filter { try a.thin(ordered[i], f) }
            return a
        }
        var loaded = Set<String>()
        for c in ordered { loaded.insert("\(c.level)/\(c.x)/\(c.y)") }

        // 1. Nodes, matched on OSM id. Local cells first, so "global id < nLocal" means the node lies in a loaded local cell.
        var nodeMap = [UInt64: UInt32](minimumCapacity: A.reduce(0) { $0 + $1.osm.count })
        var nOsm: [UInt64] = [], nLL: [Int32] = [], nFlags: [UInt16] = []
        // Room for every cell's share at once: an array that grows by doubling copies itself and, for a moment, holds both copies.
        let allNodes = A.reduce(0) { $0 + $1.osm.count }, allEdges = A.reduce(0) { $0 + $1.tgt.count }
        nOsm.reserveCapacity(allNodes); nLL.reserveCapacity(2 * allNodes); nFlags.reserveCapacity(allNodes)
        var nodeGlobal: [[UInt32]] = []
        var nLocal = 0, sawHighway = false
        for (ci, a) in A.enumerated() {
            if ordered[ci].level != "local" && !sawHighway { sawHighway = true; nLocal = nOsm.count }
            var g = [UInt32](repeating: 0, count: a.osm.count)
            for i in 0..<a.osm.count {
                if let id = nodeMap[a.osm[i]] { g[i] = id; continue }
                let id = UInt32(nOsm.count)
                nodeMap[a.osm[i]] = id
                nOsm.append(a.osm[i]); nLL.append(a.latlon[2 * i]); nLL.append(a.latlon[2 * i + 1]); nFlags.append(a.nflags[i])
                g[i] = id
            }
            if !a.cut.isEmpty {
                st.cutNodes.append(contentsOf: [Bool](repeating: false, count: nOsm.count - st.cutNodes.count))
                for i in a.cut.indices where a.cut[i] { st.cutNodes[Int(g[i])] = true }
            }
            nodeGlobal.append(g)
        }
        if !sawHighway { nLocal = nOsm.count }
        st.localNodes = nLocal
        let n = nOsm.count
        st.nodes = n

        // 2. Edges: source, target and where the record comes from. A highway-level edge whose source node is in a loaded local cell is
        // the same edge as the local cell's (same key): left out. Parallel roads between the same two nodes are different edges and stay.
        var eSrc: [UInt32] = [], eTgt: [UInt32] = []
        eSrc.reserveCapacity(allEdges); eTgt.reserveCapacity(allEdges)
        var edgeGlobalTmp: [[Int32]] = []  // per cell: local edge -> position in the unsorted list, -1 if left out
        var loadedLocal = Set<CellTile>(), loadedHw = Set<CellTile>()
        for c in ordered { if c.level == "local" { loadedLocal.insert(CellTile(c.x, c.y)); st.localZoom = c.zoom } else { loadedHw.insert(CellTile(c.x, c.y)) } }
        st.localTiles = loadedLocal
        for (ci, a) in A.enumerated() {
            let isLocal = ordered[ci].level == "local"
            var bNode = 0
            for (k, e) in a.bEdge.enumerated() {
                while Int(a.first[bNode + 1]) <= Int(e) { bNode += 1 }
                let t = CellTile(Int(a.bCell[k] >> 16), Int(a.bCell[k] & 0xFFFF)), id = nodeGlobal[ci][bNode]
                if isLocal { if !loadedLocal.contains(t) { st.frontier.append((id, t)) } }
                else if !loadedHw.contains(t) && Int(id) >= nLocal { st.hwFrontier.append((id, t)) }
            }
            var map = [Int32](repeating: -1, count: a.tgt.count)
            var k = 0, nodeI = 0
            for j in 0..<a.tgt.count {
                while Int(a.first[nodeI + 1]) <= j { nodeI += 1 }
                var border: UInt64? = nil
                if a.tgt[j] == NONE {
                    while k < a.bEdge.count && Int(a.bEdge[k]) < j { k += 1 }
                    if k < a.bEdge.count && Int(a.bEdge[k]) == j { border = a.bOsm[k] }
                }
                let s = nodeGlobal[ci][nodeI]
                if !isLocal && Int(s) < nLocal { st.skippedDuplicates += 1; continue }
                let t: UInt32
                if let b = border {
                    guard let id = nodeMap[b] else { st.droppedBorder += 1; continue }
                    t = id
                } else if a.tgt[j] != NONE { t = nodeGlobal[ci][Int(a.tgt[j])] } else { throw CellError.corrupt("border edge without a border row") }
                map[j] = Int32(eSrc.count)
                eSrc.append(s); eTgt.append(t)
            }
            edgeGlobalTmp.append(map)
        }
        let m = eSrc.count
        st.edges = m
        // order by source (stable): CSR
        var firstOut = [UInt32](repeating: 0, count: n + 1)
        for s in eSrc { firstOut[Int(s) + 1] += 1 }
        for i in 0..<n { firstOut[i + 1] += firstOut[i] }
        var fill = firstOut
        var newPos = [UInt32](repeating: 0, count: m)  // unsorted -> final edge id
        for i in 0..<m { let s = Int(eSrc[i]); newPos[i] = fill[s]; fill[s] += 1 }
        var final = [Int32](repeating: 0, count: m)  // final edge id -> unsorted index
        for i in 0..<m { final[Int(newPos[i])] = Int32(i) }

        // 3. Tables, renumbered into one: strings, attrs (+ lanes, conditionals, week masks), labels, geometry.
        var strings: [UInt8] = [0, 0]
        var strBase = [UInt32](), laneBase = [UInt32](), condBase = [UInt32](), weekBase = [UInt32](), attrMap = [[UInt32]](), labelMap = [[UInt32]]()
        var attrs = [UInt32](repeating: 0, count: 8), labels = [UInt32](repeating: 0, count: 4), signs = [UInt32](repeating: 0, count: 2)
        var lanes: [UInt16] = [], conds: [UInt8] = [], weeks: [UInt8] = []
        var zones: [String] = []
        for ai in A.indices {
            let a = A[ai]
            A[ai].strings = []; A[ai].attrs = []; A[ai].lanes = []; A[ai].labels = []; A[ai].signs = []; A[ai].tgt = []  // copied below, not read again
            // this cell's zone indices -> indices into the joined list; a cell without the field is read as before (index 0)
            var zoneMap: [UInt8] = []
            for z in ordered[ai].meta["timezones"] as? [String] ?? [] {
                if let i = zones.firstIndex(of: z) { zoneMap.append(UInt8(i)); continue }
                guard zones.count < 255 else { throw CellError.corrupt("more than 255 time zones") }
                zoneMap.append(UInt8(zones.count)); zones.append(z)
            }
            let sb = UInt32(strings.count)
            strBase.append(sb)
            strings.append(contentsOf: a.strings.dropFirst(2))
            func rs(_ s: UInt32) -> UInt32 { s == 0 ? 0 : sb + s - 2 }
            laneBase.append(UInt32(lanes.count)); lanes.append(contentsOf: a.lanes)
            let cb = UInt32(conds.count / 24), wb = UInt32(weeks.count / 84)
            condBase.append(cb); weekBase.append(wb)
            var cc = a.conds
            for r in 0..<(cc.count / 24) {
                let o = 24 * r
                if !zoneMap.isEmpty {
                    guard Int(cc[o + 3]) < zoneMap.count else { throw CellError.corrupt("conditional time zone") }
                    cc[o + 3] = zoneMap[Int(cc[o + 3])]
                }
                let wm = cc.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o + 12, as: UInt32.self) }
                let raw = cc.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o + 16, as: UInt32.self) }
                withUnsafeBytes(of: wm == NONE ? NONE : wm + wb) { for i in 0..<4 { cc[o + 12 + i] = $0[i] } }
                withUnsafeBytes(of: rs(raw)) { for i in 0..<4 { cc[o + 16 + i] = $0[i] } }
            }
            conds.append(contentsOf: cc); weeks.append(contentsOf: a.weeks)
            var am = [UInt32]()
            am.reserveCapacity(a.attrs.count / 8)
            for r in 0..<(a.attrs.count / 8) {
                let row = a.attrs[(8 * r)..<(8 * r + 8)]
                if row.allSatisfy({ $0 == 0 }) { am.append(0); continue }
                let at = attrs.count
                am.append(UInt32(at / 8)); attrs.append(contentsOf: row)
                if attrs[at + 4] != NONE { attrs[at + 4] += laneBase.last! }
                if attrs[at + 5] != NONE { attrs[at + 5] += cb }
            }
            attrMap.append(am)
            var lm = [UInt32]()
            lm.reserveCapacity(a.labels.count / 4)
            for r in 0..<(a.labels.count / 4) {
                let row = a.labels[(4 * r)..<(4 * r + 4)], sg = a.signs[(2 * r)..<(2 * r + 2)]
                if row.allSatisfy({ rs($0) == 0 }) && sg.allSatisfy({ rs($0) == 0 }) { lm.append(0); continue }
                lm.append(UInt32(labels.count / 4))
                for v in row { labels.append(rs(v)) }
                for v in sg { signs.append(rs(v)) }
            }
            labelMap.append(lm)
        }
        // shape points: one run per road piece; both directions of a piece share a run even when their edges are in different cells.
        // Runs with the same hash are chained through `runList`, so that a piece does not cost an array of its own.
        var geom: [Int32] = []
        let allPoints = A.reduce(0) { $0 + $1.geom.count }
        geom.reserveCapacity(allPoints)
        var runHead = [UInt64: Int32](), runList: [(start: UInt32, count: Int32, next: Int32)] = []
        runHead.reserveCapacity(allEdges / 2); runList.reserveCapacity(allEdges / 2)
        /// `g`, `runOf`: the cell's points, and the run already made for each of its runs (NONE: none yet).
        func run(_ g: [Int32], _ runOf: inout [UInt32], _ gf: UInt32, _ cnt: Int) -> UInt32 {
            if runOf[Int(gf)] != NONE { return runOf[Int(gf)] }
            var h = fnvOffset
            for i in (2 * Int(gf))..<(2 * Int(gf) + 2 * cnt) { h = (h ^ UInt64(UInt32(bitPattern: g[i]))) &* fnvPrime }
            h = (h ^ UInt64(cnt)) &* fnvPrime
            var next = runHead[h] ?? -1
            while next >= 0 {
                let cand = runList[Int(next)]
                if Int(cand.count) == cnt {
                    var same = true
                    for i in 0..<(2 * cnt) where geom[2 * Int(cand.start) + i] != g[2 * Int(gf) + i] { same = false; break }
                    if same { runOf[Int(gf)] = cand.start; return cand.start }
                }
                next = cand.next
            }
            let start = UInt32(geom.count / 2)
            geom.append(contentsOf: g[(2 * Int(gf))..<(2 * Int(gf) + 2 * cnt)])
            runList.append((start, Int32(cnt), runHead[h] ?? -1))
            runHead[h] = Int32(runList.count - 1)
            runOf[Int(gf)] = start
            return start
        }

        // 4. Output sections.
        var wayIds = [UInt64](repeating: 0, count: m), kord = [UInt8](repeating: 0, count: m)
        var edgeRec = [UInt8](repeating: 0, count: 32 * m)
        // Cell by cell, and a cell's edge columns and shape points go as soon as they are written: together they are the most a join holds.
        for ci in A.indices {
            let points = A[ci].geom
            var runOf = [UInt32](repeating: NONE, count: points.count / 2)
            edgeRec.withUnsafeMutableBytes { rec in
                let o = Out(p: rec.baseAddress!)
                for j in edgeGlobalTmp[ci].indices where edgeGlobalTmp[ci][j] >= 0 {
                    let u = Int(edgeGlobalTmp[ci][j]), f = Int(newPos[u]), b = 32 * f
                    o.put(eTgt[u], b); o.put(A[ci].w[j], b + 4); o.put(A[ci].len[j], b + 8)
                    let cnt = A[ci].gc[j]
                    o.put(A[ci].gf[j] == NONE || cnt == 0 ? NONE : run(points, &runOf, A[ci].gf[j], Int(cnt)), b + 12)
                    o.put(attrMap[ci][Int(A[ci].attr[j])], b + 16); o.put(labelMap[ci][Int(A[ci].label[j])], b + 20)
                    o.put(cnt, b + 24); o.put(A[ci].eflags[j], b + 26); o.put(A[ci].rc[j], b + 28); o.put(A[ci].sp[j], b + 29)
                    wayIds[f] = A[ci].way[j]; kord[f] = A[ci].kord[j]
                }
            }
            A[ci].w = []; A[ci].len = []; A[ci].eflags = []; A[ci].rc = []; A[ci].sp = []; A[ci].way = []; A[ci].kord = []
            A[ci].gf = []; A[ci].gc = []; A[ci].attr = []; A[ci].label = []; A[ci].geom = []
            attrMap[ci] = []; labelMap[ci] = []
        }
        runHead = [:]; runList = []; attrMap = []; labelMap = []
        // reverse CSR
        var revFirst = [UInt32](repeating: 0, count: n + 1)
        for u in 0..<m { revFirst[Int(eTgt[Int(final[u])]) + 1] += 1 }
        for i in 0..<n { revFirst[i + 1] += revFirst[i] }
        var rfill = revFirst
        var revRec = [UInt32](repeating: 0, count: 2 * m)
        for f in 0..<m {
            let t = Int(eTgt[Int(final[f])]), k = Int(rfill[t]); rfill[t] += 1
            revRec[2 * k] = eSrc[Int(final[f])]; revRec[2 * k + 1] = UInt32(f)
        }
        // features: every row of a cell whose edge is kept, sorted by (edge, frac)
        // rows are kept flat and sorted through an index: one small array per row costs more than the rows
        var featRows: [UInt8] = []
        featRows.reserveCapacity(A.reduce(0) { $0 + $1.feat.count })
        for (ci, a) in A.enumerated() {
            let sb = strBase[ci]
            for r in 0..<(a.feat.count / 12) {
                let o = 12 * r
                let le = a.feat.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: o, as: UInt32.self)) }
                guard le < edgeGlobalTmp[ci].count, edgeGlobalTmp[ci][le] >= 0 else { continue }
                let ge = newPos[Int(edgeGlobalTmp[ci][le])]
                let detail = a.feat.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self) }
                let at = featRows.count
                featRows.append(contentsOf: a.feat[o..<(o + 12)])
                withUnsafeBytes(of: ge) { for i in 0..<4 { featRows[at + i] = $0[i] } }
                withUnsafeBytes(of: detail == 0 ? 0 : sb + detail - 2) { for i in 0..<4 { featRows[at + 4 + i] = $0[i] } }
            }
        }
        var feats = [UInt8](repeating: 0, count: featRows.count)
        featRows.withUnsafeBytes { src in
            func key(_ i: Int) -> (UInt32, UInt16) { (src.loadUnaligned(fromByteOffset: 12 * i, as: UInt32.self), src.loadUnaligned(fromByteOffset: 12 * i + 8, as: UInt16.self)) }
            var order = Array(0..<(src.count / 12))
            order.sort { key($0) < key($1) }
            feats.withUnsafeMutableBytes { dst in
                for (k, i) in order.enumerated() where src.count > 0 { memcpy(dst.baseAddress! + 12 * k, src.baseAddress! + 12 * i, 12) }
            }
        }
        featRows = []

        // 5. Turn restrictions: by edge key, in the cell of their first edge. Local cells win over highway-level duplicates.
        var trRows: [(first: UInt32, edges: [UInt32], applies: UInt32, exc: UInt32, cond: UInt32)] = []
        // Restrictions already added. Two restrictions on the same edges are one only if they also agree on who they apply to, who is
        // exempt and when: a truck-only or time-limited ban must not hide another ban on the same turn.
        struct Seen: Hashable { var edges: [UInt64], applies: UInt32, except: UInt32, cond: [UInt8] }
        var seen = Set<Seen>()
        func condKey(_ row: UInt32) -> [UInt8] {
            guard row != NONE else { return [] }
            let o = 24 * Int(row)
            var k = Array(conds[o..<(o + 12)])  // key, vehicle condition, parse, zone, value, threshold
            k[3] = 0  // not the zone: the copy in a highway-level cell carries its tile's zone, and the local cell's copy (read first) wins
            let wm = conds.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o + 12, as: UInt32.self) }
            if wm != NONE { k += weeks[(84 * Int(wm))..<(84 * Int(wm) + 84)] }
            return k
        }
        /// The edge with this key, and whether both its end nodes are loaded (an edge to a node that is not loaded was dropped as a border edge).
        func edgeId(_ way: UInt64, _ src: UInt64, _ tgt: UInt64, _ ord: UInt64) -> (id: UInt32?, nodesLoaded: Bool) {
            guard let s = nodeMap[src], let t = nodeMap[tgt] else { return (nil, false) }
            for e in Int(firstOut[Int(s)])..<Int(firstOut[Int(s) + 1]) where wayIds[e] == way && kord[e] == UInt8(truncatingIfNeeded: ord) && eTgt[Int(final[e])] == t { return (UInt32(e), true) }
            return (nil, true)
        }
        for (ci, a) in A.enumerated() {
            var pos = 0
            for r in 0..<(a.trMeta.count / 4) {
                let cnt = Int(a.trMeta[4 * r])
                defer { pos += cnt }
                let key = Array(a.trKeys[(4 * pos)..<(4 * (pos + cnt))])
                let condRow = a.trMeta[4 * r + 3] == NONE ? NONE : a.trMeta[4 * r + 3] + condBase[ci]
                let id = Seen(edges: key, applies: a.trMeta[4 * r + 1], except: a.trMeta[4 * r + 2], cond: condKey(condRow))
                if seen.contains(id) { continue }
                var ids: [UInt32] = [], unknown = false
                for k in 0..<cnt {
                    let t = a.trCell[pos + k], lvl = ordered[ci].level
                    if !loaded.contains("\(lvl)/\(t >> 16)/\(t & 0xFFFF)") { unknown = true }
                    let r = edgeId(key[4 * k], key[4 * k + 1], key[4 * k + 2], key[4 * k + 3])
                    if let id = r.id { ids.append(id) } else if !r.nodesLoaded || filter != nil { unknown = true }
                }
                if unknown { st.unknownRestrictions += 1; continue }
                if ids.count != cnt { st.unresolvedRestrictions += 1; continue }
                seen.insert(id)
                trRows.append((ids[0], ids, a.trMeta[4 * r + 1], a.trMeta[4 * r + 2], condRow))
            }
        }
        trRows.sort { $0.first < $1.first }
        st.restrictions = trRows.count
        var trRec = [UInt8](repeating: 0, count: 12 * trRows.count), trEdges: [UInt32] = []
        trRec.withUnsafeMutableBytes { rec in
            let o = Out(p: rec.baseAddress!)
            for (i, r) in trRows.enumerated() {
                o.put(UInt32(trEdges.count), 12 * i); o.put(UInt8(r.edges.count), 12 * i + 4); o.put(UInt8(r.applies), 12 * i + 5)
                o.put(UInt16(r.exc), 12 * i + 6); o.put(r.cond, 12 * i + 8)
                trEdges.append(contentsOf: r.edges)
            }
        }

        // 6. Metadata and the file.
        var meta: [String: Any] = ["region": "cells", "built_at": first.meta["graph_built_at"] ?? "", "osm_timestamp": "", "cells": ordered.count]
        if let c = first.meta["country"] { meta["country"] = c }
        if !zones.isEmpty { meta["timezones"] = zones }
        let metaBytes = [UInt8](try JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]))
        var latlonBytes = [UInt8](repeating: 0, count: 8 * n)
        nLL.withUnsafeBytes { src in latlonBytes.withUnsafeMutableBytes { $0.copyMemory(from: src) } }
        // Sections are written from the arrays they are in, without a second copy of each.
        var secs: [(id: UInt32, rec: UInt32, len: Int, read: ((UnsafeRawBufferPointer) throws -> Void) throws -> Void)] = []
        func add<T>(_ id: UInt32, _ rec: Int, _ a: [T]) {
            secs.append((id, UInt32(rec), a.count * MemoryLayout<T>.stride, { body in try a.withUnsafeBytes(body) }))
        }
        // nothing below looks anything up by node key or reads the cells
        nodeMap = [:]; A = []; edgeGlobalTmp = []; seen = []; eSrc = []; eTgt = []; final = []; newPos = []; fill = []; rfill = []; kord = []
        add(1, 8, latlonBytes); add(2, 2, nFlags); add(3, 4, firstOut); add(4, 32, edgeRec); add(5, 4, revFirst); add(6, 8, revRec)
        add(7, 32, attrs); add(8, 16, labels); add(9, 2, lanes); add(10, 8, geom); add(11, 24, conds); add(12, 84, weeks)
        add(13, 12, trRec); add(14, 4, trEdges); add(15, 0, strings); add(16, 8, wayIds); add(17, 8, nOsm.map { $0 & 0x00FF_FFFF_FFFF_FFFF });  // the OSM id, without the repeat count
         add(18, 0, metaBytes)
        add(19, 8, signs); add(20, 12, feats)
        nLL = []; latlonBytes = []; nFlags = []; firstOut = []; edgeRec = []; revFirst = []; revRec = []; attrs = []; labels = []; lanes = []
        geom = []; conds = []; weeks = []; trRec = []; trEdges = []; strings = []; wayIds = []; nOsm = []; signs = []; feats = []
        var off = 32 + 32 * secs.count
        var offs: [Int] = []
        for s in secs { off = (off + 15) & ~15; offs.append(off); off += s.len }
        let total = (off + 15) & ~15
        var head = [UInt8](repeating: 0, count: 32 + 32 * secs.count)
        head.withUnsafeMutableBytes { h in
            let o = Out(p: h.baseAddress!)
            o.put(UInt32(0x5247_424C), 0); o.put(UInt16(1), 4); o.put(UInt16(4), 6); o.put(UInt32(secs.count), 8)
            o.put(UInt32(n), 12); o.put(UInt32(m), 16); o.put(UInt32(0), 20); o.put(UInt64(total), 24)
            for (i, s) in secs.enumerated() {
                let e = 32 + 32 * i
                o.put(s.id, e); o.put(s.rec, e + 4); o.put(UInt64(offs[i]), e + 8); o.put(UInt64(s.len), e + 16)
            }
        }
        st.graphBytes = total
        let g: Graph
        if let dir = scratch {
            let u = dir.appendingPathComponent("join-\(UUID().uuidString).graph")
            guard FileManager.default.createFile(atPath: u.path, contents: nil) else { throw CellError.io("cannot write \(u.lastPathComponent)") }
            defer { try? FileManager.default.removeItem(at: u) }  // the mapping keeps the bytes
            let out = try FileHandle(forWritingTo: u)
            do {
                defer { try? out.close() }
                try out.write(contentsOf: head)
                for i in secs.indices where secs[i].len > 0 {
                    try out.seek(toOffset: UInt64(offs[i]))
                    try secs[i].read { b in
                        try out.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: b.baseAddress!), count: b.count, deallocator: .none))
                    }
                    secs[i].read = { _ in }  // the array is on disk: let it go
                }
                try out.truncate(atOffset: UInt64(total))
            }
            g = try Graph(path: u.path)
        } else {
            let buf = UnsafeMutableRawPointer.allocate(byteCount: total, alignment: 16)
            memset(buf, 0, total)
            head.withUnsafeBytes { buf.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            for i in secs.indices where secs[i].len > 0 {
                try secs[i].read { b in (buf + offs[i]).copyMemory(from: b.baseAddress!, byteCount: b.count) }
                secs[i].read = { _ in }
            }
            g = try Graph(base: UnsafeRawPointer(buf), length: total, verifyCRC: false, release: { buf.deallocate() })
        }
        st.seconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
        return (g, st)
    }
}
