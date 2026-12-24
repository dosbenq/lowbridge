import Foundation

/// Rounds the bends of the `roads` layer in a Protomaps vector tile, so that z14 tiles stretched to z16-19 draw curves and
/// not polygons. A gentle or moderate bend (5 to 70 degrees) becomes a short quadratic Bezier. Line ends, vertices two
/// roads share (junctions), points on or outside the tile edge and sharp corners stay where they are. The roads layer is
/// written back at twice the extent so the new points do not land on a coarse grid; every other layer is copied byte for
/// byte. Anything that does not parse returns the tile unchanged.
public enum RoadSmoothing {
    static let layerName = "roads"
    static let minZoom = 13
    static let minTurn = 5.0, maxTurn = 70.0  // degrees
    static let maxTrim = 12.0, maxShare = 0.45  // metres along each segment, and of its length

    /// `tile` is plain (not gzipped) protobuf; `z`/`y` give the tile's size on the ground.
    public static func smooth(tile: Data, z: Int, y: Int) -> Data {
        guard z >= minZoom, z <= 30, y >= 0, y < 1 << z else { return tile }
        let lat = atan(sinh(.pi * (1 - 2 * (Double(y) + 0.5) / Double(1 << z))))
        return smooth(tile: tile, metresPerTile: 40_075_016.686 * cos(lat) / Double(1 << z))
    }

    static func smooth(tile: Data, metresPerTile: Double) -> Data {
        guard metresPerTile > 0 else { return tile }
        let b = [UInt8](tile)
        do {
            var out: [UInt8] = []
            out.reserveCapacity(b.count + b.count / 2)
            var changed = false
            for f in try fields(b, 0..<b.count) {
                if f.number == 3, f.wire == 2, let layer = try rewrite(layer: b, f.payload, metresPerTile: metresPerTile) {
                    appendBytes(&out, 3, layer)
                    changed = true
                } else {
                    out += b[f.all]
                }
            }
            return changed ? Data(out) : tile
        } catch {
            return tile
        }
    }

    // MARK: layer

    private struct Point: Hashable { var x: Int, y: Int }
    private struct Malformed: Error {}
    private struct Feature {
        var fields: [Field]
        var type: UInt64 = 0
        var geometry: [UInt32]?
        var parts: [[Point]] = []  // line features only
    }

    /// The layer's new payload, or nil to keep it as it is (another layer, or nothing to round).
    private static func rewrite(layer b: [UInt8], _ range: Range<Int>, metresPerTile: Double) throws -> [UInt8]? {
        let top = try fields(b, range)
        guard let name = top.last(where: { $0.number == 1 && $0.wire == 2 }), b[name.payload].elementsEqual(layerName.utf8) else { return nil }
        var extent = 4096
        if let e = top.last(where: { $0.number == 5 }) {
            guard e.wire == 0, e.value > 0, e.value <= 1 << 20 else { throw Malformed() }
            extent = Int(e.value)
        }
        var features: [Feature] = []
        for f in top where f.number == 2 {
            guard f.wire == 2 else { throw Malformed() }
            var feature = Feature(fields: try fields(b, f.payload))
            for g in feature.fields {
                if g.number == 3 {
                    guard g.wire == 0 else { throw Malformed() }
                    feature.type = g.value
                } else if g.number == 4 {
                    guard g.wire == 2, feature.geometry == nil else { throw Malformed() }
                    var p = g.payload.lowerBound, values: [UInt32] = []
                    while p < g.payload.upperBound {
                        let v = try varint(b, &p, g.payload.upperBound)
                        guard v <= UInt64(UInt32.max) else { throw Malformed() }
                        values.append(UInt32(v))
                    }
                    feature.geometry = values
                }
            }
            if feature.type == 2, let g = feature.geometry { feature.parts = try lines(g) }
            features.append(feature)
        }

        // How many times each vertex is used by any road: two or more is a junction (or a loop). And where every line ends.
        let perUnit = metresPerTile / Double(extent)
        let longest = maxTrim / perUnit
        let cell = max(8, Int(min(longest, 1e6)) + 2)
        var uses: [Point: Int] = [:]
        var ends: [Point: [Point]] = [:]  // by grid cell
        for f in features {
            for part in f.parts {
                var last: Point?
                for p in part where p != last { uses[p, default: 0] += 1; last = p }
                for p in [part[0], part[part.count - 1]] { ends[Point(x: p.x / cell, y: p.y / cell), default: []].append(p) }
            }
        }

        let k = extent <= 4096 ? 2 : 1
        var rounded = false
        var smoothed: [[[Point]]] = []
        for f in features {
            smoothed.append(f.parts.map { part in
                var line: [Point] = []
                line.reserveCapacity(part.count)
                for p in part where p != line.last { line.append(p) }
                guard line.count > 1 else { return part.map { Point(x: $0.x * k, y: $0.y * k) } }
                var out = [Point(x: line[0].x * k, y: line[0].y * k)]
                func add(_ x: Double, _ y: Double) {
                    let p = Point(x: Int(x.rounded()), y: Int(y.rounded()))
                    if p != out.last { out.append(p) }
                }
                for i in 1..<line.count {
                    let v = line[i]
                    guard i < line.count - 1, v.x > 0, v.x < extent, v.y > 0, v.y < extent, uses[v] == 1,
                          let c = curve(line[i - 1], v, line[i + 1], extent: extent, longest: longest, ends: ends, cell: cell)
                    else { add(Double(v.x * k), Double(v.y * k)); continue }
                    // About 8 degrees a step, but no steps shorter than a metre or so.
                    let n = max(1, min(Int((c.turn / 8).rounded(.up)), Int(2 * c.trim * perUnit)))
                    for s in 0...n {
                        let t = Double(s) / Double(n), u = 1 - t
                        let wa = u * u * c.trim, wb = t * t * c.trim  // B(t) = v + u²·trim·ua + t²·trim·ub
                        add((Double(v.x) + wa * c.ax + wb * c.bx) * Double(k), (Double(v.y) + wa * c.ay + wb * c.by) * Double(k))
                    }
                    rounded = true
                }
                return out
            })
        }
        guard rounded else { return nil }

        var out: [UInt8] = []
        out.reserveCapacity(range.count * 2)
        var i = 0, hasExtent = false
        for f in top {
            if f.number == 2 {
                let feature = features[i], parts = smoothed[i]
                i += 1
                var body: [UInt8] = []
                for g in feature.fields {
                    if g.number == 4, let geometry = feature.geometry {
                        appendBytes(&body, 4, try feature.type == 2 ? encode(parts) : scale(geometry, by: k))
                    } else {
                        body += b[g.all]
                    }
                }
                appendBytes(&out, 2, body)
            } else if f.number == 5 {
                appendVarint(&out, 5 << 3)
                appendVarint(&out, UInt64(extent * k))
                hasExtent = true
            } else {
                out += b[f.all]
            }
        }
        if !hasExtent {
            appendVarint(&out, 5 << 3)
            appendVarint(&out, UInt64(extent * k))
        }
        return out
    }

    /// The bend at `v`: how far to trim along each segment (tile units) and the unit directions back to `a` and on to `b`;
    /// nil to leave the vertex alone.
    private static func curve(_ a: Point, _ v: Point, _ b: Point, extent: Int, longest: Double, ends: [Point: [Point]], cell: Int)
        -> (trim: Double, turn: Double, ax: Double, ay: Double, bx: Double, by: Double)? {
        let inX = Double(v.x - a.x), inY = Double(v.y - a.y), outX = Double(b.x - v.x), outY = Double(b.y - v.y)
        let la = hypot(inX, inY), lb = hypot(outX, outY)
        let turn = abs(atan2(inX * outY - inY * outX, inX * outX + inY * outY)) * 180 / .pi
        guard turn >= minTurn, turn <= maxTurn else { return nil }
        let ax = -inX / la, ay = -inY / la, bx = outX / lb, by = outY / lb
        var trim = min(longest, maxShare * la, maxShare * lb)
        // The curve stays inside the tile, so it meets the neighbouring tile's straight copy of the segment at the seam.
        for (dx, dy) in [(ax, ay), (bx, by)] {
            if dx > 0 { trim = min(trim, Double(extent - v.x) / dx) } else if dx < 0 { trim = min(trim, Double(v.x) / -dx) }
            if dy > 0 { trim = min(trim, Double(extent - v.y) / dy) } else if dy < 0 { trim = min(trim, Double(v.y) / -dy) }
        }
        // A road can end on this one between two vertices (simplification dropped the shared node): stop short of it.
        for cx in (v.x / cell - 1)...(v.x / cell + 1) {
            for cy in (v.y / cell - 1)...(v.y / cell + 1) {
                for e in ends[Point(x: cx, y: cy)] ?? [] where e != v {
                    let ex = Double(e.x - v.x), ey = Double(e.y - v.y)
                    if hypot(ex, ey) <= 1.5 { return nil }
                    for (dx, dy) in [(ax, ay), (bx, by)] {
                        let along = ex * dx + ey * dy
                        if along > 0, along < trim, abs(ex * dy - ey * dx) <= 1.5 { trim = along }
                    }
                }
            }
        }
        return trim >= 1 ? (trim, turn, ax, ay, bx, by) : nil
    }

    // MARK: geometry

    private static func zigzag(_ v: UInt32) -> Int { Int(Int32(bitPattern: (v >> 1) ^ (0 &- (v & 1)))) }
    private static func zigzag(_ v: Int) throws -> UInt32 {
        guard let n = Int32(exactly: v) else { throw Malformed() }
        return UInt32(bitPattern: (n << 1) ^ (n >> 31))
    }

    /// A line geometry's commands as absolute points: repeats of MoveTo(1) then LineTo(n).
    private static func lines(_ g: [UInt32]) throws -> [[Point]] {
        var parts: [[Point]] = [], x = 0, y = 0, i = 0
        func next() throws -> Point {
            guard i + 1 < g.count else { throw Malformed() }
            x += zigzag(g[i]); y += zigzag(g[i + 1]); i += 2
            guard abs(x) < 1 << 24, abs(y) < 1 << 24 else { throw Malformed() }
            return Point(x: x, y: y)
        }
        while i < g.count {
            guard g[i] == 9 else { throw Malformed() }  // MoveTo, once
            i += 1
            var part = [try next()]
            guard i < g.count, g[i] & 7 == 2, g[i] >> 3 > 0 else { throw Malformed() }
            let n = Int(g[i] >> 3)
            i += 1
            for _ in 0..<n { part.append(try next()) }
            parts.append(part)
        }
        return parts
    }

    private static func encode(_ parts: [[Point]]) throws -> [UInt8] {
        var out: [UInt8] = [], x = 0, y = 0
        func put(_ p: Point) throws {
            appendVarint(&out, UInt64(try zigzag(p.x - x)))
            appendVarint(&out, UInt64(try zigzag(p.y - y)))
            x = p.x; y = p.y
        }
        for part in parts {
            appendVarint(&out, 9)
            try put(part[0])
            appendVarint(&out, UInt64((part.count - 1) << 3 | 2))
            for p in part.dropFirst() { try put(p) }
        }
        return out
    }

    /// Points and polygons in the roads layer: the same shape on the finer grid (every delta times `k`).
    private static func scale(_ g: [UInt32], by k: Int) throws -> [UInt8] {
        var out: [UInt8] = [], i = 0
        while i < g.count {
            let command = g[i] & 7, count = Int(g[i] >> 3)
            appendVarint(&out, UInt64(g[i]))
            i += 1
            if command == 7 { continue }  // ClosePath has no parameters
            guard command == 1 || command == 2, count <= (g.count - i) / 2 else { throw Malformed() }
            for _ in 0..<count * 2 {
                appendVarint(&out, UInt64(try zigzag(zigzag(g[i]) * k)))
                i += 1
            }
        }
        return out
    }

    // MARK: protobuf

    private struct Field {
        var number: Int, wire: Int
        var all: Range<Int>  // tag through the last byte
        var payload: Range<Int>  // wire type 2 only
        var value: UInt64  // wire type 0 only
    }

    private static func fields(_ b: [UInt8], _ range: Range<Int>) throws -> [Field] {
        var out: [Field] = [], p = range.lowerBound
        let end = range.upperBound
        while p < end {
            let start = p
            let tag = try varint(b, &p, end)
            let number = tag >> 3, wire = Int(tag & 7)
            guard number > 0, number < 1 << 29 else { throw Malformed() }
            var payload = p..<p, value: UInt64 = 0
            switch wire {
            case 0: value = try varint(b, &p, end)
            case 1: guard end - p >= 8 else { throw Malformed() }; p += 8
            case 5: guard end - p >= 4 else { throw Malformed() }; p += 4
            case 2:
                let n = try varint(b, &p, end)
                guard n <= UInt64(end - p) else { throw Malformed() }
                payload = p..<p + Int(n)
                p = payload.upperBound
            default: throw Malformed()
            }
            out.append(Field(number: Int(number), wire: wire, all: start..<p, payload: payload, value: value))
        }
        return out
    }

    private static func varint(_ b: [UInt8], _ p: inout Int, _ end: Int) throws -> UInt64 {
        var v: UInt64 = 0, shift: UInt64 = 0
        while p < end, shift < 64 {
            let c = b[p]
            p += 1
            v |= UInt64(c & 0x7f) << shift
            if c < 0x80 { return v }
            shift += 7
        }
        throw Malformed()
    }

    private static func appendVarint(_ out: inout [UInt8], _ v: UInt64) {
        var v = v
        while v >= 0x80 { out.append(UInt8(v & 0x7f) | 0x80); v >>= 7 }
        out.append(UInt8(v))
    }

    private static func appendBytes(_ out: inout [UInt8], _ number: Int, _ bytes: [UInt8]) {
        appendVarint(&out, UInt64(number << 3 | 2))
        appendVarint(&out, UInt64(bytes.count))
        out += bytes
    }
}
