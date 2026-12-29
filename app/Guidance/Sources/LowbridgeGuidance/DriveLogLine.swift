import Foundation

/// The route a drive took, kept small: thinned to what a map line needs and stored as an encoded polyline (5 decimals, about 1 m).
public enum DriveLine {
    public struct Point: Codable, Equatable, Sendable {
        public var lat: Double, lon: Double
        public init(_ lat: Double, _ lon: Double) { self.lat = lat; self.lon = lon }

        /// Flat-earth distance: exact enough for the few hundred metres it is asked about.
        public func meters(to o: Point) -> Double {
            let k = 111_320.0, x = (o.lon - lon) * k * cos((lat + o.lat) / 2 * .pi / 180), y = (o.lat - lat) * k
            return (x * x + y * y).squareRoot()
        }
    }

    /// Douglas-Peucker: drops points that lie within `tolerance_m` of the line through their neighbours.
    public static func simplify(_ p: [Point], tolerance_m: Double) -> [Point] {
        guard p.count > 2 else { return p }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var spans = [(0, p.count - 1)]
        while let (a, b) = spans.popLast() {
            guard b - a > 1 else { continue }
            var far = a, d = 0.0
            for i in (a + 1)..<b {
                let x = offset(p[i], from: p[a], to: p[b])
                if x > d { d = x; far = i }
            }
            if d > tolerance_m { keep[far] = true; spans.append((a, far)); spans.append((far, b)) }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    private static func offset(_ p: Point, from a: Point, to b: Point) -> Double {
        let k = 111_320.0, kx = k * cos(a.lat * .pi / 180)
        let bx = (b.lon - a.lon) * kx, by = (b.lat - a.lat) * k
        let px = (p.lon - a.lon) * kx, py = (p.lat - a.lat) * k
        let len = bx * bx + by * by
        let t = len > 0 ? min(max((px * bx + py * by) / len, 0), 1) : 0
        let dx = px - t * bx, dy = py - t * by
        return (dx * dx + dy * dy).squareRoot()
    }

    public static func encode(_ points: [Point]) -> String {
        var out: [UInt8] = [], lat = 0, lon = 0
        func put(_ d: Int) {
            var v = d < 0 ? ~(d << 1) : d << 1
            while v >= 0x20 { out.append(UInt8((0x20 | (v & 0x1f)) + 63)); v >>= 5 }
            out.append(UInt8(v + 63))
        }
        for p in points {
            let a = Int((p.lat * 1e5).rounded()), o = Int((p.lon * 1e5).rounded())
            put(a - lat); put(o - lon); lat = a; lon = o
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// What `encode` wrote. A cut-off string gives the points before the cut.
    public static func decode(_ s: String) -> [Point] {
        let b = Array(s.utf8)
        var i = 0, lat = 0, lon = 0, out: [Point] = []
        func next() -> Int? {
            var shift = 0, v = 0
            while i < b.count, shift < 40 {
                let c = Int(b[i]) - 63; i += 1
                guard c >= 0 else { return nil }
                v |= (c & 0x1f) << shift; shift += 5
                if c < 0x20 { return v & 1 != 0 ? ~(v >> 1) : v >> 1 }
            }
            return nil
        }
        while i < b.count {
            guard let a = next(), let o = next() else { break }
            lat += a; lon += o
            out.append(Point(Double(lat) / 1e5, Double(lon) / 1e5))
        }
        return out
    }
}
