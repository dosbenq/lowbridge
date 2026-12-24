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
