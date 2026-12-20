import Foundation

/// A WGS84 point. Encodes as `[lat, lon]` (PL-1 sketch format).
public struct SketchPoint: Equatable, Sendable, Codable {
    public var lat: Double
    public var lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        guard c.count == 2 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "a point is [lat, lon]"))
        }
        lat = try c.decode(Double.self)
        lon = try c.decode(Double.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(lat)
        try c.encode(lon)
    }
}

/// Turns a freehand stroke (hundreds of touch points) into a short polyline.
/// Pure Foundation: distances are metres on a local equirectangular plane around the stroke, which is
/// accurate to well under a metre for strokes of a few tens of km.
public enum StrokeSimplifier {
    public static let defaultToleranceMetres = 50.0
    public static let defaultMinSpacingMetres = 5.0

    /// Drops near-duplicate points, then Ramer-Douglas-Peucker with `toleranceMetres`.
    /// The first and last input points are always kept (so a closed loop stays closed).
    /// Output has at least 2 points when the input has 2 or more; fewer in gives fewer out.
    public static func simplify(_ stroke: [SketchPoint], toleranceMetres: Double = defaultToleranceMetres,
                                minSpacingMetres: Double = defaultMinSpacingMetres) -> [SketchPoint] {
        let clean = stroke.filter { $0.lat.isFinite && $0.lon.isFinite }
        let spaced = dropNearDuplicates(clean, minSpacingMetres: minSpacingMetres)
        guard spaced.count > 2, toleranceMetres > 0 else { return spaced }
        let plane = Plane(spaced)
        let xy = spaced.map(plane.project)
        var keep = [Bool](repeating: false, count: spaced.count)
        keep[0] = true
        keep[spaced.count - 1] = true
        var work = [(0, spaced.count - 1)]  // explicit stack: a long stroke must not recurse deeply
        while let (a, b) = work.popLast() {
            guard b - a > 1 else { continue }
            var far = -1, farD = toleranceMetres
            for i in (a + 1)..<b {
                let d = distanceToSegment(xy[i], xy[a], xy[b])
                if d > farD { farD = d; far = i }
            }
            if far >= 0 { keep[far] = true; work.append((a, far)); work.append((far, b)) }
        }
        return zip(spaced, keep).compactMap { $1 ? $0 : nil }
    }

    /// Keeps a point only when it is at least `minSpacingMetres` from the last kept one. The final point is always kept.
    public static func dropNearDuplicates(_ stroke: [SketchPoint], minSpacingMetres: Double = defaultMinSpacingMetres) -> [SketchPoint] {
        guard stroke.count > 2, minSpacingMetres > 0 else { return stroke }
        let plane = Plane(stroke)
        var out = [stroke[0]]
        var last = plane.project(stroke[0])
        for p in stroke.dropFirst().dropLast() {
            let q = plane.project(p)
            if hypot(q.x - last.x, q.y - last.y) >= minSpacingMetres { out.append(p); last = q }
        }
        out.append(stroke[stroke.count - 1])
        return out
    }

    /// Great-circle distance in metres (haversine).
    public static func metres(_ a: SketchPoint, _ b: SketchPoint) -> Double {
        let r = 6_371_008.8, rad = Double.pi / 180
        let dLat = (b.lat - a.lat) * rad, dLon = (b.lon - a.lon) * rad
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.lat * rad) * cos(b.lat * rad) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    /// Distance in metres from `p` to the segment a-b (to the end point when a == b, as in a closed loop).
    static func distanceToSegment(_ p: XY, _ a: XY, _ b: XY) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y, len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    struct XY { var x: Double, y: Double }

    struct Plane {
        let lat0: Double, lon0: Double, kx: Double, ky: Double
        init(_ pts: [SketchPoint]) {
            let lats = pts.map(\.lat), lons = pts.map(\.lon)
            lat0 = ((lats.min() ?? 0) + (lats.max() ?? 0)) / 2
            lon0 = ((lons.min() ?? 0) + (lons.max() ?? 0)) / 2
            let mPerDeg = 6_371_008.8 * Double.pi / 180
            ky = mPerDeg
            kx = mPerDeg * cos(lat0 * Double.pi / 180)
        }
        func project(_ p: SketchPoint) -> XY { XY(x: (p.lon - lon0) * kx, y: (p.lat - lat0) * ky) }
    }
}
