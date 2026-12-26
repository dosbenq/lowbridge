// Geometry for the lane view (which lane to move into, the dotted path, and where the car is drawn). No wording or timing of directions lives here
// beyond the lane pill.
import Foundation
import LowbridgeEngine

/// "Move 2 lanes right" and the path into the lane to be in (concept UI-3, "you vs target"). Only ever from a lane estimate
/// that passed the 80% rule: with no lane known there is no hint and no path.
public enum LaneMove {
    /// Lanes to move: positive is right, negative left. Nil when the lane is unknown or already one to be in.
    /// `current` counts from the left among `laneCount` lanes. Before a lane on the left has started the numbering does not
    /// match the junction's, so then there is no hint (lanes added on the right keep the numbering). More lanes here than at the
    /// junction means a lane ends on the way and the side is unknown: no hint either.
    public static func lanes(current: Int?, laneCount: Int, moment: LaneMoment) -> Int? {
        guard let c = current, laneCount == moment.lane_count || (moment.side == "right" && laneCount < moment.lane_count),
              let t = moment.target_lanes.min(by: { abs($0 - c) < abs($1 - c) }), t != c else { return nil }
        return t - c
    }

    /// Whether a lane marked as a target is one to move into. On the approach it must run on to the exit or fork itself: a merge
    /// lane that ends before it carries the same number as the exit lane that starts later, and must never be highlighted or
    /// pointed at (it would tell the driver to move over too early, into a lane that ends).
    public static func leadsToManeuver(_ lane: CorridorLane, in c: LaneCorridor) -> Bool {
        guard lane.target else { return false }
        guard lane.branch == "approach", let junction = junction(c), let end = lane.centerline.last else { return true }
        return RouteTracker.meters(GeoPoint(latitude: end[1], longitude: end[0]), junction) < 40
    }

    /// Where the approach ends and the branch taken begins.
    private static func junction(_ c: LaneCorridor) -> GeoPoint? {
        c.lanes.first { $0.branch == "route" }?.centerline.first.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
    }

    /// The route from the car into the lanes drawn for the exit or fork: along the route line (the car is in no lane the app
    /// knows of), then sideways over the last `blend_m` into the one lane to be in, where it starts or, alongside it, ahead of
    /// the car. Empty with two or more such lanes, or once the lane is behind.
    public static func lead(corridor: LaneCorridor, route: [[Double]], from car: GeoPoint, blend_m: Double = 40, behind_m: Double = 30) -> [GeoPoint] {
        let lanes = corridor.lanes.filter { leadsToManeuver($0, in: corridor) && ($0.branch == "approach" || $0.branch == "route") }
        guard Set(lanes.filter { $0.branch == "approach" }.map(\.index)).count <= 1, lanes.filter({ $0.branch == "route" }).count <= 1,
              !lanes.isEmpty, route.count > 1 else { return [] }
        let k = cos(car.latitude * .pi / 180) * 111_195
        func xy(_ lon: Double, _ lat: Double) -> SIMD2<Double> { SIMD2((lon - car.longitude) * k, (lat - car.latitude) * 111_195) }
        let line = route.map { xy($0[0], $0[1]) }
        var along = [0.0]
        for i in 1..<line.count { let d = line[i] - line[i - 1]; along.append(along[i - 1] + (d * d).sum().squareRoot()) }
        /// Metres along the route of the point on it nearest `p`, looking from `from` on.
        func place(_ p: SIMD2<Double>, from: Double = 0) -> (s: Double, off: Double) {
            var best = (s: from, off: Double.infinity)
            for i in 1..<line.count where along[i] >= from {
                let a = line[i - 1], d = line[i] - a, l2 = (d * d).sum()
                let t = l2 > 0 ? min(max(((p - a) * d).sum() / l2, 0), 1) : 0
                let v = p - (a + d * t), off = (v * v).sum().squareRoot()
                if off < best.off { best = (along[i - 1] + t * l2.squareRoot(), off) }
                if best.off < 40, along[i - 1] > best.s + 500 { break }  // found, and the route does not come back within a lane stage
            }
            return best
        }
        func point(_ s: Double) -> SIMD2<Double> {
            let i = max(along.firstIndex { $0 >= s } ?? along.count - 1, 1)
            let t = (s - along[i - 1]) / max(along[i] - along[i - 1], 0.01)
            return line[i - 1] + (line[i] - line[i - 1]) * min(max(t, 0), 1)
        }
        let here = place(.zero)
        guard here.off < 40 else { return [] }
        let ahead = lanes.flatMap(\.centerline).map { q -> (p: SIMD2<Double>, s: Double) in
            let p = xy(q[0], q[1]); return (p, place(p, from: max(here.s - 50, 0)).s)
        }.filter { $0.s >= here.s + blend_m - 0.5 }.min { $0.s < $1.s }
        guard let b = ahead, b.s - here.s < 1500 else { return [] }
        let aside = b.p - point(b.s), turnOff = b.s - blend_m
        var out: [GeoPoint] = [], s = max(here.s - behind_m, 0)  // begins under the car: the camera is still moving up to it
        while true {
            let t = min(max((s - turnOff) / blend_m, 0), 1), v = point(s) + aside * (t * t * (3 - 2 * t))
            out.append(GeoPoint(latitude: car.latitude + v.y / 111_195, longitude: car.longitude + v.x / k))
            if s >= b.s { return out }
            s = min(s + 3, b.s)
        }
    }

    public static func phrase(_ n: Int) -> String { "Move \(abs(n)) \(abs(n) == 1 ? "lane" : "lanes") \(n > 0 ? "right" : "left")" }

    /// An S-curve from the car to the centre of the lane to be in, `ahead_m` further on. Empty when the corridor has no such
    /// lane near the car.
    public static func path(corridor: LaneCorridor, from car: GeoPoint, move: Int, current: Int, ahead_m: Double = 60) -> [GeoPoint] {
        let target = current + move
        // only once the car is alongside the lane to be in: before it starts there is nothing to move into
        if let j = junction(corridor) {
            let toJunction = RouteTracker.meters(car, j)
            let alongside = corridor.lanes.contains { l in
                l.branch == "approach" && l.index == target && leadsToManeuver(l, in: corridor)
                    && l.centerline.first.map { RouteTracker.meters(GeoPoint(latitude: $0[1], longitude: $0[0]), j) >= toJunction - 5 } == true
            }
            guard alongside else { return [] }
        }
        let lines = corridor.lanes.filter { leadsToManeuver($0, in: corridor) && ($0.index == target || $0.branch == "route") }
            .map { $0.centerline.map { GeoPoint(latitude: $0[1], longitude: $0[0]) } }
        var best: (line: [GeoPoint], i: Int, d: Double)?
        for line in lines {
            for (i, p) in line.enumerated() {
                let d = RouteTracker.meters(car, p)
                if d < (best?.d ?? .infinity) { best = (line, i, d) }
            }
        }
        guard let b = best, b.d < 40 else { return [] }
        var end = b.line[b.i], walked = 0.0
        for p in b.line[b.i...].dropFirst() {
            walked += RouteTracker.meters(end, p); end = p
            if walked >= ahead_m { break }
        }
        guard walked > 15 else { return [] }  // too little road left to draw a change of lane
        // sideways by a smoothstep, forwards evenly
        return (0...24).map { k in
            let t = Double(k) / 24, s = t * t * (3 - 2 * t)
            let along = GeoPoint(latitude: car.latitude + (b.line[b.i].latitude - car.latitude) * s, longitude: car.longitude + (b.line[b.i].longitude - car.longitude) * s)
            return GeoPoint(latitude: along.latitude + (end.latitude - b.line[b.i].latitude) * t, longitude: along.longitude + (end.longitude - b.line[b.i].longitude) * t)
        }
    }
}
