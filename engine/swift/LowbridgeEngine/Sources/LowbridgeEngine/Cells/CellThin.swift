// Which roads of a loaded cell go into the joined graph (docs/interfaces/graph_cells.md, "Long trips"). A long trip crosses a hundred
// cells and more, and nearly all their roads are side streets the route never comes near: those are left out while a cell is decoded.
import Foundation

/// A set of tiles at one zoom, asked for the nodes of one cell at a time.
struct TileSet {
    let zoom: Int
    var tiles: Set<CellTile> = []
    func contains(lat: Double, lon: Double) -> Bool { tiles.contains(cellTile(lat: lat, lon: lon, zoom: zoom)) }

    /// The tiles of the points and `ring` tiles around each.
    mutating func insert(_ pts: [(lat: Double, lon: Double)], ring: Int = 0) {
        var last: CellTile?
        for p in pts {
            let t = cellTile(lat: p.lat, lon: p.lon, zoom: zoom)
            if t == last { continue }
            last = t
            for dx in -ring...ring { for dy in -ring...ring { tiles.insert(CellTile(t.x + dx, t.y + dy)) } }
        }
    }
    /// Every tile that has a part within `km` of the point.
    mutating func insert(around p: (lat: Double, lon: Double), km: Double) {
        let dlat = km / 110.574, dlon = km / (111.320 * cos(p.lat * .pi / 180))
        let a = cellTile(lat: p.lat + dlat, lon: p.lon - dlon, zoom: zoom), b = cellTile(lat: p.lat - dlat, lon: p.lon + dlon, zoom: zoom)
        for x in a.x...max(a.x, b.x) { for y in a.y...max(a.y, b.y) { tiles.insert(CellTile(x, y)) } }
    }
}

/// The roads kept from the cells of a long trip.
struct RoadFilter {
    /// Every road that touches one of these tiles is kept: the surroundings of the stops and of the route, where costs must be exact.
    var full = TileSet(zoom: 15)
    /// Elsewhere, in the first round: roads of a local cell up to this class (graph.md `road_class`), and ferries.
    var maxClass: UInt8 = 3
    /// Elsewhere, once a route is known: the roads that can be on a route as fast (`BoundGraph`), one flag per road of a cell, by `level/x/y`.
    var possible: [String: [Bool]]?
    /// The part of the highway level that can be on a best route (`CellSkeleton`). nil: all of it.
    var highway: TileSet?
}

extension CellArrays {
    /// Marks the nodes that lie in `s`. Tile rows and columns are cut once per cell instead of projecting every node.
    private func inside(_ s: TileSet, _ c: CellFile) -> [Bool]? {
        let shift = s.zoom - c.zoom
        guard shift >= 0, shift <= 10 else { return nil }
        let k = 1 << shift, x0 = c.x << shift, y0 = c.y << shift, n = Double(1 << s.zoom)
        var on = [Bool](repeating: false, count: k * k), any = false
        for y in 0..<k { for x in 0..<k where s.tiles.contains(CellTile(x0 + x, y0 + y)) { on[y * k + x] = true; any = true } }
        var out = [Bool](repeating: false, count: osm.count)
        guard any else { return out }
        // northern edge of each row, in 1e-7 degrees
        let north = (0...k).map { atan(sinh(.pi * (1 - 2 * Double(y0 + $0) / n))) * 180 / .pi * 1e7 }
        for i in 0..<osm.count {
            let la = Double(latlon[2 * i]), lo = Double(latlon[2 * i + 1]) * 1e-7
            let x = min(max(Int((lo + 180) / 360 * n) - x0, 0), k - 1)
            var a = 0, b = k
            while b - a > 1 { let m = (a + b) / 2; if la <= north[m] { a = m } else { b = m } }
            out[i] = on[a * k + x]
        }
        return out
    }

    /// Leaves out the roads `f` does not keep, and every node, name, shape point, lane and feature only they used.
    mutating func thin(_ c: CellFile, _ f: RoadFilter) throws {
        let local = c.level == "local"
        guard let set = local || f.possible != nil ? f.full : f.highway, let near = inside(set, c) else { return }
        let possible = f.possible.map { $0["\(c.level)/\(c.x)/\(c.y)"] ?? [] }
        if let p = possible, p.count != tgt.count { throw CellError.corrupt("road flags of \(c.level)/\(c.x)/\(c.y)") }
        let nn = osm.count, ne = tgt.count, borderTo = try c.array("b_latlon", as: Int32.self)
        guard borderTo.count == 2 * bEdge.count else { throw CellError.corrupt("border table") }
        var lost = [Bool](repeating: false, count: nn)
        var keep = [Bool](repeating: false, count: ne), nodeKept = [Bool](repeating: false, count: nn), k = 0, kept = 0
        for u in 0..<nn {
            for j in Int(first[u])..<Int(first[u + 1]) {
                var on = near[u] || possible?[j] ?? (local && (rc[j] <= f.maxClass || eflags[j] & EdgeFlag.ferry != 0))
                if tgt[j] == NONE {
                    while k < bEdge.count && Int(bEdge[k]) < j { k += 1 }
                    if !on, k < bEdge.count, Int(bEdge[k]) == j { on = set.contains(lat: Double(borderTo[2 * k]) * 1e-7, lon: Double(borderTo[2 * k + 1]) * 1e-7) }
                } else {
                    on = on || near[Int(tgt[j])]
                    if on { nodeKept[Int(tgt[j])] = true }
                }
                if on { keep[j] = true; nodeKept[u] = true; kept += 1 }
                else { lost[u] = true; if tgt[j] != NONE { lost[Int(tgt[j])] = true } }
            }
        }
        if kept == ne { return }
        // nodes
        var nodeNew = [UInt32](repeating: NONE, count: nn), nOut = 0
        for u in 0..<nn where nodeKept[u] {
            nodeNew[u] = UInt32(nOut)
            osm[nOut] = osm[u]; latlon[2 * nOut] = latlon[2 * u]; latlon[2 * nOut + 1] = latlon[2 * u + 1]; nflags[nOut] = nflags[u]
            nOut += 1
        }
        // edges, in place: an edge never moves up
        var edgeNew = [UInt32](repeating: NONE, count: ne), newFirst = [UInt32](repeating: 0, count: nOut + 1), e = 0
        for u in 0..<nn {
            for j in Int(first[u])..<Int(first[u + 1]) where keep[j] {
                edgeNew[j] = UInt32(e)
                tgt[e] = tgt[j] == NONE ? NONE : nodeNew[Int(tgt[j])]
                w[e] = w[j]; len[e] = len[j]; eflags[e] = eflags[j]; rc[e] = rc[j]; sp[e] = sp[j]; way[e] = way[j]; kord[e] = kord[j]
                gf[e] = gf[j]; gc[e] = gc[j]; attr[e] = attr[j]; label[e] = label[j]
                e += 1
            }
            if nodeKept[u] { newFirst[Int(nodeNew[u]) + 1] = UInt32(e) }
        }
        first = newFirst
        func cut<T>(_ a: inout [T], _ n: Int) { a = Array(a[..<n]) }  // a new array: the old capacity is let go
        cut(&osm, nOut); cut(&latlon, 2 * nOut); cut(&nflags, nOut)
        cut(&tgt, e); cut(&w, e); cut(&len, e); cut(&eflags, e); cut(&rc, e); cut(&sp, e); cut(&way, e); cut(&kord, e); cut(&gf, e); cut(&gc, e); cut(&attr, e); cut(&label, e)
        var b = 0
        for i in 0..<bEdge.count where edgeNew[Int(bEdge[i])] != NONE { bEdge[b] = edgeNew[Int(bEdge[i])]; bOsm[b] = bOsm[i]; bCell[b] = bCell[i]; b += 1 }
        cut(&bEdge, b); cut(&bOsm, b); cut(&bCell, b)
        // strings: only those still named
        var pool: [UInt8] = [0, 0], moved: [UInt32: UInt32] = [0: 0]
        func string(_ s: UInt32) throws -> UInt32 {
            if let m = moved[s] { return m }
            let o = Int(s)
            guard o + 2 <= strings.count, case let n = Int(strings[o]) | Int(strings[o + 1]) << 8, o + 2 + n <= strings.count else { throw CellError.corrupt("string offset") }
            let m = UInt32(pool.count)
            pool.append(contentsOf: strings[o..<(o + 2 + n)])
            moved[s] = m
            return m
        }
        // attribute rows with their lanes, label rows, shape runs
        var row = [UInt32](repeating: NONE, count: attrs.count / 8), newAttrs: [UInt32] = [], newLanes: [UInt16] = []
        for j in 0..<e {
            let a = Int(attr[j])
            if row[a] == NONE {
                row[a] = UInt32(newAttrs.count / 8)
                var r = Array(attrs[(8 * a)..<(8 * a + 8)])
                let n = Int(r[3] >> 24), l = Int(r[4])
                if n > 0 && r[4] != NONE {
                    guard l + n <= lanes.count else { throw CellError.corrupt("lane row") }
                    r[4] = UInt32(newLanes.count); newLanes.append(contentsOf: lanes[l..<(l + n)])
                }
                newAttrs += r
            }
            attr[j] = row[a]
        }
        attrs = newAttrs; lanes = newLanes
        row = [UInt32](repeating: NONE, count: labels.count / 4)
        var newLabels: [UInt32] = [], newSigns: [UInt32] = []
        for j in 0..<e {
            let l = Int(label[j])
            if row[l] == NONE {
                row[l] = UInt32(newLabels.count / 4)
                for i in 0..<4 { newLabels.append(try string(labels[4 * l + i])) }
                for i in 0..<2 { newSigns.append(try string(signs[2 * l + i])) }
            }
            label[j] = row[l]
        }
        labels = newLabels; signs = newSigns
        var runs: [UInt32: UInt32] = [:], newGeom: [Int32] = []
        for j in 0..<e where gf[j] != NONE && gc[j] > 0 {
            if let r = runs[gf[j]] { gf[j] = r; continue }
            let at = UInt32(newGeom.count / 2), o = 2 * Int(gf[j])
            newGeom.append(contentsOf: geom[o..<(o + 2 * Int(gc[j]))])
            runs[gf[j]] = at; gf[j] = at
        }
        geom = newGeom
        // rules keep their rows (few); their text moves to the new pool
        for r in 0..<(conds.count / 24) {
            let s = try string(conds.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24 * r + 16, as: UInt32.self) })
            withUnsafeBytes(of: s) { for i in 0..<4 { conds[24 * r + 16 + i] = $0[i] } }
        }
        var newFeat: [UInt8] = []
        for r in 0..<(feat.count / 12) {
            let o = 12 * r
            let (fe, text) = feat.withUnsafeBytes { (Int($0.loadUnaligned(fromByteOffset: o, as: UInt32.self)), $0.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self)) }
            guard fe < ne, edgeNew[fe] != NONE else { continue }
            let at = newFeat.count
            newFeat.append(contentsOf: feat[o..<(o + 12)])
            withUnsafeBytes(of: edgeNew[fe]) { for i in 0..<4 { newFeat[at + i] = $0[i] } }
            withUnsafeBytes(of: try string(text)) { for i in 0..<4 { newFeat[at + 4 + i] = $0[i] } }
        }
        feat = newFeat; strings = pool
        self.cut = (0..<nn).filter { nodeKept[$0] }.map { lost[$0] }
        thinned = true
    }
}
