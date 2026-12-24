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

    /// Where to draw the car when the lane estimate knows the lane (80% rule): the point of that lane's centre line abreast of
    /// `snapped` (the fix on the route line), and how far it is right of the route line. Nil when the lane is unknown or the
    /// corridor cannot tell which lane it is here: then the car stays on the route line.
    /// The estimator numbers the lanes that are there now, left to right, while corridor indices are the junction's (a merge
    /// lane and the exit lane share one), so the lane is counted among those alongside and the counts must agree.
    public static func carPosition(corridor: LaneCorridor, estimate: LaneEstimate, targetLanes: [Int], snapped: GeoPoint,
                                   bearing: Double) -> (point: GeoPoint, right_m: Double)? {
        guard let lane = estimate.lane, estimate.confidence >= LaneEstimator.Params().displayThreshold else { return nil }
        func alongside(_ branch: String) -> [(point: GeoPoint, right_m: Double)] {
            corridor.lanes.filter { $0.branch == branch && $0.index >= 0 }
                .compactMap { abreast($0.centerline, of: snapped) }
                .map { ($0, LaneEstimator.lateralOffset(fix: $0, snapped: snapped, bearing: bearing)) }
                .sorted { $0.1 < $1.1 }
        }
        let approach = alongside("approach")
        if approach.count == estimate.probabilities.count, approach.indices.contains(lane) { return approach[lane] }
        // past the junction the approach lanes have ended: a car that was in a lane to the exit is on the exit's one lane
        let branch = alongside("route")
        return approach.isEmpty && targetLanes.contains(lane) && branch.count == 1 ? branch[0] : nil
    }

    /// The point of `line` ([lon, lat]) nearest `p`; nil when the line has not started or has already ended there, or is
    /// more than 15 m away.
    private static func abreast(_ line: [[Double]], of p: GeoPoint) -> GeoPoint? {
        guard line.count > 1 else { return nil }
        let k = cos(p.latitude * .pi / 180) * 111_195
        let xy = line.map { (x: ($0[0] - p.longitude) * k, y: ($0[1] - p.latitude) * 111_195) }
        var best: (d: Double, x: Double, y: Double, over_m: Double)?
        for i in 0..<(xy.count - 1) {
            let a = xy[i], dx = xy[i + 1].x - a.x, dy = xy[i + 1].y - a.y, l2 = dx * dx + dy * dy
            guard l2 > 0 else { continue }
            let t = -(a.x * dx + a.y * dy) / l2, c = min(max(t, 0), 1), x = a.x + c * dx, y = a.y + c * dy, d = hypot(x, y)
            // how far `p` lies before the line's first point or past its last, along the line
            let over = (i == 0 && t < 0 ? -t : i == xy.count - 2 && t > 1 ? t - 1 : 0) * l2.squareRoot()
            if d < (best?.d ?? .infinity) { best = (d, x, y, over) }
        }
        guard let b = best, b.d < 15, b.over_m <= 1 else { return nil }
        return GeoPoint(latitude: p.latitude + b.y / 111_195, longitude: p.longitude + b.x / k)
    }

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
