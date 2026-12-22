// Synthetic "Traffic flow" vector tiles (NAV-2): the same bytes TomTom's flow endpoint answers with (docs/interfaces/traffic.md), written from
// a made-up jam or closure along a route. Tests and the simulator's `-trafficFixture` run the real decoder, matcher, cache and engine overlay
// on them, with no request to TomTom and no TomTom data in the repository.
import Foundation

public enum SyntheticFlow {
    /// One direction of a road stretch: a polyline in travel order, its speed as a share of free flow, closed or not.
    public struct Piece {
        public var pts: [(lat: Double, lon: Double)]
        public var rel: Double
        public var closed: Bool
        public var id: String
        public init(pts: [(lat: Double, lon: Double)], rel: Double, closed: Bool = false, id: String) { self.pts = pts; self.rel = rel; self.closed = closed; self.id = id }
    }

    static func varint(_ v: UInt64) -> [UInt8] { var v = v, o: [UInt8] = []; repeat { var b = UInt8(v & 0x7F); v >>= 7; if v > 0 { b |= 0x80 }; o.append(b) } while v > 0; return o }
    static func key(_ f: Int, _ w: Int) -> [UInt8] { varint(UInt64(f << 3 | w)) }
    static func bytes(_ f: Int, _ b: [UInt8]) -> [UInt8] { key(f, 2) + varint(UInt64(b.count)) + b }
    static func zz(_ v: Int) -> UInt64 { UInt64(bitPattern: Int64((v << 1) ^ (v >> 63))) }

    /// The tile `tile` holding `pieces` (all of them: a caller passes the ones that touch the tile, see `touching`).
    public static func tile(_ tile: TileID, _ pieces: [Piece], extent: Int = 4096) -> Data {
        let n = Double(1 << tile.z)
        func px(_ p: (lat: Double, lon: Double)) -> (Int, Int) {
            let la = p.lat * .pi / 180
            let x = ((p.lon + 180) / 360 * n - Double(tile.x)) * Double(extent)
            let y = ((1 - asinh(tan(la)) / .pi) / 2 * n - Double(tile.y)) * Double(extent)
            return (Int(x.rounded()), Int(y.rounded()))
        }
        let keys = ["relative_speed", "openlr", "road_closure", "road_category"]
        var values: [[UInt8]] = [], feats: [[UInt8]] = []
        for p in pieces where p.pts.count >= 2 {
            var rel = p.rel.bitPattern.littleEndian
            let relV = withUnsafeBytes(of: &rel) { Array($0) }
            values.append(key(3, 1) + relV)                              // double
            values.append(bytes(1, Array(p.id.utf8)))                    // string
            values.append(key(7, 0) + varint(1))                         // bool true
            values.append(bytes(1, Array("street".utf8)))
            let b = values.count - 4
            var tags: [UInt64] = [0, UInt64(b), 1, UInt64(b + 1), 3, UInt64(b + 3)]
            if p.closed { tags += [2, UInt64(b + 2)] }
            var geom: [UInt64] = [], cx = 0, cy = 0
            let q = p.pts.map(px)
            geom.append(UInt64(1 | 1 << 3)); geom += [zz(q[0].0 - cx), zz(q[0].1 - cy)]; cx = q[0].0; cy = q[0].1
            geom.append(UInt64(2 | (q.count - 1) << 3))
            for r in q.dropFirst() { geom += [zz(r.0 - cx), zz(r.1 - cy)]; cx = r.0; cy = r.1 }
            feats.append(bytes(2, tags.flatMap(varint)) + key(3, 0) + varint(2) + bytes(4, geom.flatMap(varint)))
        }
        var layer = key(15, 0) + varint(2) + bytes(1, Array("Traffic flow".utf8))
        for f in feats { layer += bytes(2, f) }
        for k in keys { layer += bytes(3, Array(k.utf8)) }
        for v in values { layer += bytes(4, v) }
        layer += key(5, 0) + varint(UInt64(extent))
        return Data(bytes(3, layer))
    }

    /// The pieces that have a point within `margin_m` of `tile`'s bounds.
    public static func touching(_ tile: TileID, _ pieces: [Piece], margin_m: Double = 200) -> [Piece] {
        let b = tile.bounds, dLat = margin_m / 110_574
        return pieces.filter { p in p.pts.contains { q in
            let dLon = margin_m / (111_320 * cos(q.lat * .pi / 180))
            return q.lat >= b.s - dLat && q.lat <= b.n + dLat && q.lon >= b.w - dLon && q.lon <= b.e + dLon } }
    }

    /// The stretch of `route` from `fromM` to `toM` metres after its start, in travel order, cut into pieces of at most `maxLen_m`
    /// (flow pieces are short; a long straight polyline would also be one long match). `rel`: percent of free flow / 100.
    public static func stretch(of route: Route, fromM: Double, toM: Double, rel: Double, closed: Bool = false, id: String, maxLen_m: Double = 800) -> [Piece] {
        let c = route.geometry.coordinates
        guard c.count >= 2, toM > fromM else { return [] }
        func d(_ a: [Double], _ b: [Double]) -> Double {
            let dy = (b[1] - a[1]) * 110_574, dx = (b[0] - a[0]) * 111_320 * cos((a[1] + b[1]) / 2 * .pi / 180)
            return (dx * dx + dy * dy).squareRoot()
        }
        var out: [Piece] = [], cur: [(lat: Double, lon: Double)] = [], curLen = 0.0, at = 0.0
        func flush() { if cur.count >= 2 { out.append(Piece(pts: cur, rel: rel, closed: closed, id: "\(id)-\(out.count)")) }; cur = []; curLen = 0 }
        for i in 1..<c.count {
            let len = d(c[i - 1], c[i])
            let s = max(fromM - at, 0), e = min(toM - at, len)
            if e > s, len > 0 {
                let p0 = (lat: c[i - 1][1] + (c[i][1] - c[i - 1][1]) * s / len, lon: c[i - 1][0] + (c[i][0] - c[i - 1][0]) * s / len)
                let p1 = (lat: c[i - 1][1] + (c[i][1] - c[i - 1][1]) * e / len, lon: c[i - 1][0] + (c[i][0] - c[i - 1][0]) * e / len)
                if cur.isEmpty { cur = [p0] }
                cur.append(p1); curLen += e - s
                if curLen >= maxLen_m { flush() }
            }
            at += len
            if at >= toM { break }
        }
        flush()
        return out
    }
}
