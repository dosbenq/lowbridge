import Foundation

/// Rounds the corners of a route line for drawing only (positions, snapping and guidance keep the real one): a bend of up
/// to 150 degrees becomes a circular arc that starts at most 9 m before the corner and ends at most 9 m after it.
public enum RouteSmoothing {
    public typealias Point = (lat: Double, lon: Double)
    static let minTurn = 5.0, maxTurn = 150.0  // degrees
    static let maxTrim = 9.0, maxShare = 0.45  // metres along each segment, and of its length
    private static let metresPerDegree = 111_195.0

    /// The drawn line, with the same two ends. `at[i]` is where `line[i]` went in it (the middle of its arc), so that
    /// something cut from the line at a vertex can be cut from the drawn one.
    public static func roundCorners(_ line: [Point]) -> (line: [Point], at: [Int]) {
        guard line.count > 2 else { return (line, Array(line.indices)) }
        // Repeated points (where two edges of a route join) would hide the corner there.
        var kept = [line[0]], source = [0]
        source.reserveCapacity(line.count)
        for p in line.dropFirst() {
            let d = offset(kept[kept.count - 1], p)
            if hypot(d.x, d.y) > 0.05 { kept.append(p) }
            source.append(kept.count - 1)
        }
        let end = line[line.count - 1]
        if kept.count > 1 { kept[kept.count - 1] = end } else { kept.append(end) }

        var out = [kept[0]], moved = [0]
        out.reserveCapacity(kept.count * 2)
        for i in 1..<kept.count - 1 {
            let v = kept[i]
            let a = offset(v, kept[i - 1]), b = offset(v, kept[i + 1])  // metres east and north of the corner
            let la = hypot(a.x, a.y), lb = hypot(b.x, b.y)
            let ix = -a.x / la, iy = -a.y / la, ox = b.x / lb, oy = b.y / lb  // unit directions in and out
            let turn = atan2(ix * oy - iy * ox, ix * ox + iy * oy)  // signed, left positive
            let degrees = abs(turn) * 180 / .pi
            let trim = min(maxTrim, maxShare * la, maxShare * lb)
            guard degrees >= minTurn, degrees <= maxTurn, trim >= 0.2 else {
                moved.append(out.count)
                out.append(v)
                continue
            }
            let r = trim / tan(abs(turn) / 2), side: Double = turn > 0 ? 1 : -1
            let sx = -ix * trim, sy = -iy * trim  // where the arc starts
            let cx = sx - iy * side * r, cy = sy + ix * side * r
            let from = atan2(sy - cy, sx - cx)
            let steps = 2 * max(1, Int((degrees / 20).rounded(.up)))  // about 10 degrees a step; even, for the middle
            let east = metresPerDegree * cos(v.lat * .pi / 180)
            moved.append(out.count + steps / 2)
            for s in 0...steps {
                let t = from + turn * Double(s) / Double(steps)
                out.append((v.lat + (cy + r * sin(t)) / metresPerDegree, v.lon + (cx + r * cos(t)) / east))
            }
        }
        moved.append(out.count)
        out.append(kept[kept.count - 1])
        return (out, source.map { moved[$0] })
    }

    private static func offset(_ a: Point, _ b: Point) -> (x: Double, y: Double) {
        ((b.lon - a.lon) * metresPerDegree * cos(a.lat * .pi / 180), (b.lat - a.lat) * metresPerDegree)
    }
}
