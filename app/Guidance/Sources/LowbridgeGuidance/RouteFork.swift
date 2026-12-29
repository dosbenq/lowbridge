import Foundation
import LowbridgeEngine

/// Where a new route, planned from the car's place, leaves the route being driven, and what to call the other way.
/// Geometry is `[lon, lat]` pairs, as in `Route`.
public enum RouteFork {
    /// Two points on the same road, the same distance along it, are within this (both lines are the graph's own points).
    static let same_m = 8.0

    /// Metres from the start of `new` to where it leaves `old`; nil when it never does. `from_m`: about where along `old` the car is.
    /// The lines are compared point against point at the same distance along each, so a loop that comes back to the same road
    /// (a detour the new route cuts off) counts as leaving.
    public static func ahead_m(old: [[Double]], from_m: Double, new: [[Double]]) -> Double? {
        guard old.count > 1, new.count > 1 else { return nil }
        let along = lengths(old), newAlong = lengths(new)
        // where on `old` the new route starts
        var start = (d: Double.infinity, at: from_m)
        for i in 0..<(old.count - 1) where along[i + 1] >= from_m - 300 && along[i] <= from_m + 300 {
            let p = project(new[0], old[i], old[i + 1])
            if p.d < start.d { start = (p.d, along[i] + p.t * (along[i + 1] - along[i])) }
        }
        guard start.d <= 30 else { return 0 }
        var seg = 0, shared = 0.0
        for j in new.indices {
            let s = start.at + newAlong[j]
            if s > along[along.count - 1] + same_m { return shared }
            while seg < old.count - 2 && along[seg + 1] < s { seg += 1 }
            let len = along[seg + 1] - along[seg], t = len > 0 ? min(max((s - along[seg]) / len, 0), 1) : 0
            let q = [old[seg][0] + t * (old[seg + 1][0] - old[seg][0]), old[seg][1] + t * (old[seg + 1][1] - old[seg][1])]
            if meters(q, new[j]) > same_m + start.d { return shared }
            shared = newAlong[j]
        }
        return nil
    }

    /// The road that names the other way: the longest stretch of `new` past the fork that is off `old`, by its number if it has one.
    /// nil when no such stretch is long enough to be worth naming.
    public static func via(new: Route, old: [[Double]], fork_m: Double) -> String? {
        let c = new.geometry.coordinates, ms = new.maneuvers
        guard c.count > 1, old.count > 1 else { return nil }
        var at = 0.0, best: (name: String, m: Double)?
        for (i, m) in ms.enumerated() {
            defer { at += m.distance_m }
            guard at + m.distance_m > fork_m + 100, m.distance_m >= 400 else { continue }
            let from = min(max(m.geometry_index, 0), c.count - 1), to = i + 1 < ms.count ? min(max(ms[i + 1].geometry_index, from), c.count - 1) : c.count - 1
            // the middle of the stretch off the old line: the same highway after the two have joined again does not count
            let mid = c[(from + to) / 2]
            guard (0..<(old.count - 1)).allSatisfy({ project(mid, old[$0], old[$0 + 1]).d > 40 }) else { continue }
            let number = m.ref.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let name = number.isEmpty ? m.road : number
            if !name.isEmpty && m.distance_m > (best?.m ?? 0) { best = (name, m.distance_m) }
        }
        return best?.name
    }

    static func meters(_ a: [Double], _ b: [Double]) -> Double {
        111_195 * hypot(a[1] - b[1], (a[0] - b[0]) * cos(a[1] * .pi / 180))
    }

    private static func lengths(_ c: [[Double]]) -> [Double] {
        var d = [0.0]
        for i in c.indices.dropFirst() { d.append(d[i - 1] + meters(c[i - 1], c[i])) }
        return d
    }

    /// Distance from `p` to the segment `a`–`b`, and where along it (0...1) the nearest point is.
    private static func project(_ p: [Double], _ a: [Double], _ b: [Double]) -> (d: Double, t: Double) {
        let k = cos(p[1] * .pi / 180) * 111_195
        let ax = (a[0] - p[0]) * k, ay = (a[1] - p[1]) * 111_195, dx = (b[0] - a[0]) * k, dy = (b[1] - a[1]) * 111_195
        let len2 = dx * dx + dy * dy, t = len2 > 0 ? min(max(-(ax * dx + ay * dy) / len2, 0), 1) : 0
        return (hypot(ax + t * dx, ay + t * dy), t)
    }
}
