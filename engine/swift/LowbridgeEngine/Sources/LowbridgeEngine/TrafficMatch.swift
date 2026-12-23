// Live traffic flow tiles to a TrafficOverlay (LB-199): the Swift port of the LB-195 smoke test (scripts/lb195/tomtom.py and
// match.py, docs/interfaces/traffic.md "Matching TomTom pieces to edges"). Pure Foundation, no network: the caller fetches the
// tiles (the app's TrafficService, or the measurement harness) and hands over their bytes. Nothing here is kept after the call.
//
// 1. Decode the vector tile (MVT, layer "Traffic flow"): one directed line piece per road direction with relative_speed and
//    road_closure. Pieces repeated across tiles are dropped by (openlr, start point to 5 m), keeping the longest.
// 2. Sample each piece every 8 m; a sample hits an edge sample (edges sampled the same way) within 15 m whose bearing is within
//    35 degrees (both are directed).
// 3. A piece matches when 70% of its samples hit; its edges are those with at least 2 hits (1 when the edge has 1 sample).
// 4. An edge hit by several pieces gets their hit-weighted harmonic mean of relative_speed (a time-weighted mean); closed when
//    any of its matched pieces is closed.
import Foundation

public struct TileID: Hashable, Codable, Comparable, CustomStringConvertible {
    public var z: Int, x: Int, y: Int
    public init(z: Int, x: Int, y: Int) { self.z = z; self.x = x; self.y = y }
    public static func < (a: TileID, b: TileID) -> Bool { (a.z, a.x, a.y) < (b.z, b.x, b.y) }
    public var description: String { "\(z)/\(x)/\(y)" }

    /// The Web Mercator (XYZ) tile containing a point.
    public static func containing(lat: Double, lon: Double, z: Int) -> TileID {
        let n = Double(1 << z), la = min(max(lat, -85.0511), 85.0511) * .pi / 180
        let x = Int(((lon + 180) / 360 * n).rounded(.down)), y = Int(((1 - asinh(tan(la)) / .pi) / 2 * n).rounded(.down))
        return TileID(z: z, x: min(max(x, 0), (1 << z) - 1), y: min(max(y, 0), (1 << z) - 1))
    }
    /// Latitude and longitude of a point given in tile units (x + px / extent).
    public static func lonLat(z: Int, x: Double, y: Double) -> (lat: Double, lon: Double) {
        let n = Double(1 << z)
        return (atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi, x / n * 360 - 180)
    }
    /// (south, west, north, east) in degrees.
    public var bounds: (s: Double, w: Double, n: Double, e: Double) {
        let a = Self.lonLat(z: z, x: Double(x), y: Double(y)), b = Self.lonLat(z: z, x: Double(x + 1), y: Double(y + 1))
        return (b.lat, a.lon, a.lat, b.lon)
    }
}

/// One direction of a road stretch from a flow tile.
public struct FlowPiece {
    public var points: [(lat: Double, lon: Double)]
    public var relativeSpeed: Double?  // 0 to 1 against free flow
    public var closed: Bool
    public var openlr: String?
    public var roadCategory: String?
    public var tile: TileID
}

public struct MVTError: Error { public var message: String }

/// Minimal Mapbox Vector Tile (protobuf) reader: enough for line layers and their tags.
public enum MVT {
    enum Value { case string(String), double(Double), int(Int64), bool(Bool) }

    struct Reader {
        let b: [UInt8]; var i = 0
        var atEnd: Bool { i >= b.count }
        mutating func varint() throws -> UInt64 {
            var r: UInt64 = 0, s: UInt64 = 0
            while true {
                guard i < b.count, s < 64 else { throw MVTError(message: "truncated varint") }
                let c = b[i]; i += 1
                r |= UInt64(c & 0x7F) << s
                if c < 0x80 { return r }
                s += 7
            }
        }
        /// (field, wire type, varint value or nil, bytes or nil)
        mutating func field() throws -> (f: Int, v: UInt64?, bytes: ArraySlice<UInt8>?) {
            let k = try varint(), f = Int(k >> 3)
            switch k & 7 {
            case 0: return (f, try varint(), nil)
            case 1: guard i + 8 <= b.count else { throw MVTError(message: "truncated") }; i += 8; return (f, nil, b[(i - 8)..<i])
            case 2:
                let n = Int(try varint()); guard n >= 0, i + n <= b.count else { throw MVTError(message: "truncated") }
                i += n; return (f, nil, b[(i - n)..<i])
            case 5: guard i + 4 <= b.count else { throw MVTError(message: "truncated") }; i += 4; return (f, nil, b[(i - 4)..<i])
            default: throw MVTError(message: "bad wire type")
            }
        }
    }

    static func packed(_ s: ArraySlice<UInt8>) throws -> [UInt32] {
        var r = Reader(b: Array(s)), out: [UInt32] = []
        while !r.atEnd { out.append(UInt32(truncatingIfNeeded: try r.varint())) }
        return out
    }

    static func value(_ s: ArraySlice<UInt8>) throws -> Value? {
        var r = Reader(b: Array(s)), v: Value?
        while !r.atEnd {
            let (f, n, bytes) = try r.field()
            switch f {
            case 1: v = bytes.map { .string(String(decoding: $0, as: UTF8.self)) }
            case 2: if let b = bytes, b.count == 4 { v = .double(Double(Float(bitPattern: b.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }))) }
            case 3: if let b = bytes, b.count == 8 { v = .double(Double(bitPattern: b.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) })) }
            case 4: v = n.map { .int(Int64(bitPattern: $0)) }
            case 5: v = n.map { .int(Int64(bitPattern: $0)) }
            case 6: v = n.map { .int(Int64(bitPattern: $0 >> 1) ^ -Int64(bitPattern: $0 & 1)) }
            case 7: v = n.map { .bool($0 != 0) }
            default: break
            }
        }
        return v
    }

    /// Line parts of a geometry command stream, in tile units.
    static func lines(_ cmds: [UInt32]) -> [[(Int, Int)]] {
        var parts: [[(Int, Int)]] = [], cur: [(Int, Int)] = [], x = 0, y = 0, i = 0
        func zz(_ v: UInt32) -> Int { Int(v >> 1) ^ -Int(v & 1) }
        while i < cmds.count {
            let op = cmds[i] & 7, cnt = Int(cmds[i] >> 3); i += 1
            if op == 1 || op == 2 {
                for _ in 0..<cnt {
                    guard i + 1 < cmds.count else { break }
                    x += zz(cmds[i]); y += zz(cmds[i + 1]); i += 2
                    if op == 1, !cur.isEmpty { parts.append(cur); cur = [] }
                    cur.append((x, y))
                }
            } else if op == 7, let f = cur.first { cur.append(f) }
        }
        if !cur.isEmpty { parts.append(cur) }
        return parts
    }

    /// The line pieces of the "Traffic flow" layer of a decoded (not gzipped) flow tile.
    public static func flowPieces(_ data: Data, tile: TileID, layer: String = "Traffic flow") throws -> [FlowPiece] {
        var top = Reader(b: Array(data)), out: [FlowPiece] = []
        while !top.atEnd {
            let (f, _, lb) = try top.field()
            guard f == 3, let lb else { continue }
            var r = Reader(b: Array(lb)), name = "", extent = 4096.0, keys: [String] = [], vals: [Value?] = [], feats: [ArraySlice<UInt8>] = []
            while !r.atEnd {
                let (lf, n, bytes) = try r.field()
                switch lf {
                case 1: name = bytes.map { String(decoding: $0, as: UTF8.self) } ?? ""
                case 2: if let b = bytes { feats.append(b) }
                case 3: keys.append(bytes.map { String(decoding: $0, as: UTF8.self) } ?? "")
                case 4: vals.append(try bytes.flatMap { try value($0) })
                case 5: extent = Double(n ?? 4096)
                default: break
                }
            }
            guard name == layer else { continue }
            for fb in feats {
                var fr = Reader(b: Array(fb)), tags: [UInt32] = [], type: UInt64 = 0, geom: [UInt32] = []
                while !fr.atEnd {
                    let (ff, n, bytes) = try fr.field()
                    switch ff {
                    case 2: if let b = bytes { tags = try packed(b) }
                    case 3: type = n ?? 0
                    case 4: if let b = bytes { geom = try packed(b) }
                    default: break
                    }
                }
                guard type == 2 else { continue }
                var props: [String: Value] = [:]
                var t = 0
                while t + 1 < tags.count {
                    let k = Int(tags[t]), v = Int(tags[t + 1]); t += 2
                    if k < keys.count, v < vals.count, let val = vals[v] { props[keys[k]] = val }
                }
                var rel: Double?
                switch props["relative_speed"] { case .double(let d): rel = d; case .int(let i): rel = Double(i); default: rel = nil }
                var closed = false
                switch props["road_closure"] {
                case .bool(let b): closed = b
                case .int(let i): closed = i != 0
                case .string(let s): closed = !s.isEmpty && s != "false" && s != "0"
                case .double(let d): closed = d != 0
                case nil: closed = false
                }
                var openlr: String?, cat: String?
                if case .string(let s) = props["openlr"] { openlr = s }
                if case .string(let s) = props["road_category"] { cat = s }
                for part in lines(geom) where part.count >= 2 {
                    let pts = part.map { TileID.lonLat(z: tile.z, x: Double(tile.x) + Double($0.0) / extent, y: Double(tile.y) + Double($0.1) / extent) }
                    out.append(FlowPiece(points: pts, relativeSpeed: rel, closed: closed, openlr: openlr, roadCategory: cat, tile: tile))
                }
            }
        }
        return out
    }
}

/// Counts from one overlay build (for logs and the measurement; no speeds).
public struct TrafficMatchStats: Codable, Equatable {
    public var tiles = 0, pieces = 0, duplicates = 0, matched = 0, edges = 0, closed = 0
    public var decode_ms = 0.0, index_ms = 0.0, match_ms = 0.0, edge_samples = 0  // where the time goes
    public var matchRate: Double { pieces > 0 ? Double(matched) / Double(pieces) : 0 }
}

extension Engine {
    public static let flowZoom = 12
    static let matchStep = 8.0, matchRadius = 15.0, matchMaxTurn = 35.0, matchMinCover = 0.7

    /// Flow tiles (zoom 12) within `margin_m` of the first `horizon_s` of a route, at its typical maneuver times.
    /// `from_m`: start the horizon that many metres into the route (a drive in progress: the part ahead of the car).
    public static func corridorTiles(route: Route, horizon_s: Double = 2400, margin_m: Double = 1000, zoom: Int = flowZoom, from_m: Double = 0) -> [TileID] {
        let c = route.geometry.coordinates
        guard c.count >= 2 else { return c.first.map { [TileID.containing(lat: $0[1], lon: $0[0], z: zoom)] } ?? [] }
        // Time at each geometry point: each maneuver's duration spread over its stretch by length.
        var cum = [0.0]
        for i in 1..<c.count { cum.append(cum[i - 1] + dist((c[i - 1][1], c[i - 1][0]), (c[i][1], c[i][0]))) }
        var tAt = [Double](repeating: .infinity, count: c.count)
        let ms = route.maneuvers.sorted { $0.geometry_index < $1.geometry_index }
        var t0 = 0.0
        for (k, m) in ms.enumerated() {
            let a = min(max(m.geometry_index, 0), c.count - 1), b = k + 1 < ms.count ? min(max(ms[k + 1].geometry_index, a), c.count - 1) : c.count - 1
            let len = cum[b] - cum[a]
            for i in a...b where tAt[i] == .infinity || i == a { tAt[i] = t0 + (len > 0 ? (cum[i] - cum[a]) / len * m.duration_s : 0) }
            t0 += m.duration_s
        }
        if ms.isEmpty { for i in c.indices { tAt[i] = cum.last! > 0 ? cum[i] / cum.last! * route.duration_s : 0 } }
        var tiles = Set<TileID>()
        let dLat = margin_m / 110_574
        let first = max(1, (cum.firstIndex { $0 >= from_m } ?? c.count - 1)), base = from_m > 0 ? tAt[first - 1] : 0
        for i in first..<c.count {
            guard tAt[i - 1] - base <= horizon_s else { break }
            let a = (c[i - 1][1], c[i - 1][0]), b = (c[i][1], c[i][0])
            let k = max(1, Int(dist(a, b) / 100))
            for s in 0...k {
                let f = Double(s) / Double(k), lat = a.0 + (b.0 - a.0) * f, lon = a.1 + (b.1 - a.1) * f
                let dLon = margin_m / (111_320 * cos(lat * .pi / 180))
                for la in [lat - dLat, lat, lat + dLat] { for lo in [lon - dLon, lon, lon + dLon] { tiles.insert(.containing(lat: la, lon: lo, z: zoom)) } }
            }
        }
        return tiles.sorted()
    }

    /// Builds the overlay from fetched flow tiles (decoded bytes, not gzipped). Runs under the request lock (it reads the snap index).
    /// A tile that does not decode is skipped and not counted. `age_s`, `observed_at` and `source` are copied into the overlay.
    public func trafficOverlay(tiles: [(TileID, Data)], age_s: Double, observed_at: String? = nil, source: String? = "TomTom") -> (TrafficOverlay, TrafficMatchStats) {
        requestLock.lock(); defer { requestLock.unlock() }
        var st = TrafficMatchStats()
        func ms(_ t: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 }
        var t0 = DispatchTime.now().uptimeNanoseconds
        // 1. Decode, drop repeats across tiles.
        var best: [String: FlowPiece] = [:], keep: [FlowPiece] = [], lenOf: [String: Double] = [:]
        for (id, data) in tiles.sorted(by: { $0.0 < $1.0 }) {
            guard let ps = try? MVT.flowPieces(data, tile: id) else { continue }
            st.tiles += 1
            for p in ps {
                st.pieces += 1
                guard let o = p.openlr else { keep.append(p); continue }
                let s = p.points[0], c = cos(s.lat * .pi / 180)
                let key = "\(o)|\(Int((s.lon * 111_320 * c / 5).rounded()))|\(Int((s.lat * 110_574 / 5).rounded()))"
                let l = zip(p.points, p.points.dropFirst()).reduce(0.0) { $0 + dist($1.0, $1.1) }
                if let prev = lenOf[key] { st.duplicates += 1; if prev >= l { continue } }
                best[key] = p; lenOf[key] = l
            }
        }
        st.pieces -= st.duplicates
        st.decode_ms = ms(t0)
        let pieces = keep + best.keys.sorted().map { best[$0]! }
        // 2-3. Match tile by tile (edge samples of one tile area at a time keep memory small).
        var hits: [Int: (w: Double, wOverRel: Double, closed: Bool, rel: Bool)] = [:]
        let byTile = Dictionary(grouping: pieces.indices, by: { pieces[$0].tile })
        for tile in byTile.keys.sorted() {
            let idx = byTile[tile]!
            var s = 90.0, w = 180.0, n = -90.0, e = -180.0
            for i in idx { for p in pieces[i].points { s = min(s, p.lat); n = max(n, p.lat); w = min(w, p.lon); e = max(e, p.lon) } }
            let pad = 0.0006  // about 50 m
            t0 = DispatchTime.now().uptimeNanoseconds
            let index = EdgeSamples(self, s: s - pad, w: w - pad, n: n + pad, e: e + pad, near: idx.map { pieces[$0] })
            st.index_ms += ms(t0); st.edge_samples += index.x.count
            t0 = DispatchTime.now().uptimeNanoseconds
            defer { st.match_ms += ms(t0) }
            for i in idx {
                let p = pieces[i]
                guard let votes = index.match(p) else { continue }
                st.matched += 1
                for (edge, v) in votes {
                    var h = hits[edge] ?? (0, 0, false, false)
                    if p.closed { h.closed = true }
                    if let r = p.relativeSpeed, !p.closed {
                        let rel = min(max(r, 0.05), 1.0)
                        h.w += Double(v); h.wOverRel += Double(v) / rel; h.rel = true
                    }
                    hits[edge] = h
                }
            }
        }
        // 4. One value per edge.
        var edges: [[Int]] = [], closed: [Int] = []
        for e in hits.keys.sorted() {
            let h = hits[e]!
            if h.closed { closed.append(e); continue }
            guard h.rel, h.wOverRel > 0 else { continue }
            edges.append([e, min(max(Int((h.w / h.wOverRel * 100).rounded()), 5), 100)])
        }
        st.edges = edges.count; st.closed = closed.count
        let o = TrafficOverlay(edges: edges, closed: closed.isEmpty ? nil : closed, age_s: age_s, observed_at: observed_at,
                               graph_built_at: info.built_at.isEmpty ? nil : info.built_at, source: source)
        return (o, st)
    }
}

/// Edge samples every 8 m in a box, in local metres, bucketed on a 15 m grid.
struct EdgeSamples {
    let lat0: Double, kx: Double, ky = 110_574.0
    var x: [Double] = [], y: [Double] = [], br: [Double] = [], edge: [Int32] = []
    var count: [Int32: Int] = [:]  // samples per edge
    var order: [Int32] = [], sortedKeys: [Int64] = []
    static let cell = Engine.matchRadius

    /// Only edges passing within about 100 m of a piece are sampled (most of a tile is streets with no flow data); that cannot drop
    /// a sample within 15 m of a piece sample.
    init(_ eng: Engine, s: Double, w: Double, n: Double, e: Double, near pieces: [FlowPiece]) {
        lat0 = (s + n) / 2; kx = 111_320 * cos(lat0 * .pi / 180)
        let si = eng.snapIndex, g = eng.graph
        let coarse = 100.0
        var busy = Set<Int64>(), wide = Set<Int64>()  // 100 m cells near a piece; 500 m cells near one (cheap first test on edge ends)
        func ck(_ px: Double, _ py: Double) -> Int64 { Int64((px / coarse).rounded(.down)) << 32 ^ Int64((py / coarse).rounded(.down)) & 0xFFFF_FFFF }
        for p in pieces {
            Self.sample(p.points.map { (p0: (lat: Double, lon: Double)) in (p0.lon * kx, (p0.lat - lat0) * ky) }, step: 25) { px, py, _ in
                let cx = Int64((px / coarse).rounded(.down)), cy = Int64((py / coarse).rounded(.down))
                for dx in -1...1 { for dy in -1...1 { busy.insert((cx + Int64(dx)) << 32 ^ (cy + Int64(dy)) & 0xFFFF_FFFF) } }
                let wx = Int64((px / 500).rounded(.down)), wy = Int64((py / 500).rounded(.down))
                for dx in -1...1 { for dy in -1...1 { wide.insert((wx + Int64(dx)) << 32 ^ (wy + Int64(dy)) & 0xFFFF_FFFF) } }
            }
        }
        let r0 = max(Int((s - si.minLat) / SnapIndex.cell), 0), r1 = min(Int((n - si.minLat) / SnapIndex.cell), si.rows - 1)
        let c0 = max(Int((w - si.minLon) / SnapIndex.cell), 0), c1 = min(Int((e - si.minLon) / SnapIndex.cell), si.cols - 1)
        var cand: [UInt32] = []
        if r0 <= r1 && c0 <= c1 {
            for r in r0...r1 { for c in c0...c1 {
                let k = r * si.cols + c
                cand.append(contentsOf: si.items[Int(si.first[k])..<Int(si.first[k + 1])])
            } }
        }
        cand.sort()
        var keys: [Int64] = [], last: UInt32? = nil
        let (kx0, ky0, la0) = (kx, ky, lat0)
        func wk(_ p: (lat: Double, lon: Double)) -> Int64 {
            Int64((p.lon * kx0 / 500).rounded(.down)) << 32 ^ Int64(((p.lat - la0) * ky0 / 500).rounded(.down)) & 0xFFFF_FFFF
        }
        for eid in cand {
            if eid == last { continue }
            last = eid
            // An edge up to 250 m long lies within 250 m of its source, and a "busy" cell is within 200 m of a piece: a source over
            // 500 m from every piece sample (outside the 3x3 block of 500 m cells) cannot be near one. Skip it unread.
            if g.lengthM(Int(eid)) <= 250 && !wide.contains(wk(g.coord(node: g.source(Int(eid))))) { continue }
            let pts = g.shape(Int(eid)).map { xy($0.lat, $0.lon) }
            var close = false
            for i in 0..<pts.count where !close {
                if busy.contains(ck(pts[i].0, pts[i].1)) { close = true; break }
                if i + 1 < pts.count {
                    let d = ((pts[i + 1].0 - pts[i].0) * (pts[i + 1].0 - pts[i].0) + (pts[i + 1].1 - pts[i].1) * (pts[i + 1].1 - pts[i].1)).squareRoot()
                    let k = Int(d / 50)
                    if k > 0 { for j in 1...k where busy.contains(ck(pts[i].0 + (pts[i + 1].0 - pts[i].0) * Double(j) / Double(k + 1), pts[i].1 + (pts[i + 1].1 - pts[i].1) * Double(j) / Double(k + 1))) { close = true; break } }
                }
            }
            guard close else { continue }
            let before = x.count
            Self.sample(pts) { px, py, b in x.append(px); y.append(py); br.append(b); edge.append(Int32(eid)); keys.append(key(px, py)) }
            if x.count > before { count[Int32(eid)] = x.count - before }
        }
        // Bucket by grid cell: sample order sorted by cell key, and the range of each key.
        var pairs = zip(keys, 0..<Int32(keys.count)).map { (k: $0, i: $1) }
        pairs.sort { $0.k < $1.k || ($0.k == $1.k && $0.i < $1.i) }
        order = pairs.map(\.i); sortedKeys = pairs.map(\.k)
    }

    /// Indices of the samples in grid cell `k`.
    func bucket(_ k: Int64) -> ArraySlice<Int32> {
        var lo = 0, hi = sortedKeys.count
        while lo < hi { let m = (lo + hi) / 2; if sortedKeys[m] < k { lo = m + 1 } else { hi = m } }
        var end = lo
        while end < sortedKeys.count && sortedKeys[end] == k { end += 1 }
        return order[lo..<end]
    }

    func xy(_ lat: Double, _ lon: Double) -> (Double, Double) { (lon * kx, (lat - lat0) * ky) }
    func key(_ px: Double, _ py: Double) -> Int64 { Int64((px / Self.cell).rounded(.down)) << 32 ^ Int64((py / Self.cell).rounded(.down)) & 0xFFFF_FFFF }

    /// Points every `step` m along a polyline, with the bearing of their segment (degrees, math convention: 0 = east, ccw).
    static func sample(_ pts: [(Double, Double)], step: Double = Engine.matchStep, _ body: (Double, Double, Double) -> Void) {
        for i in 0..<max(pts.count - 1, 0) {
            let dx = pts[i + 1].0 - pts[i].0, dy = pts[i + 1].1 - pts[i].1, d = (dx * dx + dy * dy).squareRoot()
            if d < 0.5 { continue }
            let k = max(1, Int((d / step).rounded())), a = atan2(dy, dx) * 180 / .pi
            for j in 0..<k { let t = (Double(j) + 0.5) / Double(k); body(pts[i].0 + dx * t, pts[i].1 + dy * t, a) }
        }
    }

    /// Edge id -> sample hits for a matched piece; nil when under 70% of the piece's samples hit.
    func match(_ p: FlowPiece) -> [Int: Int]? {
        var total = 0, covered = 0, votes: [Int32: Int] = [:]
        let r2 = Engine.matchRadius * Engine.matchRadius
        Self.sample(p.points.map { xy($0.lat, $0.lon) }) { px, py, b in
            total += 1
            let cx = Int64((px / Self.cell).rounded(.down)), cy = Int64((py / Self.cell).rounded(.down))
            var here: [Int32] = []  // edges hit by this sample (a handful: an array beats a set)
            for dx in -1...1 { for dy in -1...1 {
                for i in bucket((cx + Int64(dx)) << 32 ^ (cy + Int64(dy)) & 0xFFFF_FFFF) {
                    let j = Int(i), ex = x[j] - px, ey = y[j] - py
                    guard ex * ex + ey * ey <= r2 else { continue }
                    let d = abs((br[j] - b + 540).truncatingRemainder(dividingBy: 360) - 180)
                    if d <= Engine.matchMaxTurn, !here.contains(edge[j]) { here.append(edge[j]) }
                }
            } }
            if !here.isEmpty { covered += 1; for e in here { votes[e, default: 0] += 1 } }
        }
        guard total > 0, Double(covered) / Double(total) >= Engine.matchMinCover else { return nil }
        var out: [Int: Int] = [:]
        for (e, v) in votes where v >= min(2, count[e] ?? 1) { out[Int(e)] = v }
        return out
    }
}
