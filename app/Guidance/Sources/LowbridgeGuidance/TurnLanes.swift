import Foundation
import LowbridgeEngine

// Lanes on the map at a city turn (the Inlay design). There is no lane estimate at a city turn, so the car is never drawn in a lane:
// it stays at road level on the route line, and the lanes are a short painted stretch ahead of it, ending at the stop line, with the
// lane or lanes for the turn in violet. The stretch shortens as the car comes up to it and goes before the car would be on it. This
// departs from the freeway rule (LB-067: under 80% sure, no lanes), so the app keeps it behind one switch (`TurnLaneLayers.enabled`).

/// A city turn whose lane data is good enough to draw.
public struct TurnLaneGuide: Equatable {
    public var maneuverIndex: Int
    public var corridorIndex: Int     // into `route.lane_corridors`
    public var setback_m: Double      // from the end of the lanes (the stop line) to the maneuver point
}

/// What to paint for one position of the car.
public struct TurnLaneBlock: Equatable {
    public struct Mark: Equatable { public var line: [[Double]], dashed: Bool, yellow: Bool }
    public var length_m: Double
    public var lanes: [[[Double]]]        // centre lines of the lanes not for the turn
    public var targets: [[[Double]]]      // of the lane or lanes to be in (`preferred`)
    public var also: [[[Double]]]         // and of the others the turn can be made from
    public var marks: [Mark]
    public var arrows: [LaneArrow]
    /// From the route line into the one lane for the turn and round into the road taken; empty with two or more, where a line
    /// would pick one of them. `approach` is its part up to the stop line.
    public var path: [[Double]]
    public var approach: [[Double]]
    /// The stretch of the route line that `path` stands in for, so the route is not drawn twice; nil without a path.
    public var cut: TurnLaneCut?
}

/// A stretch of the route line, in metres before and after the maneuver at `index` of the route's geometry.
public struct TurnLaneCut: Equatable {
    public var index: Int
    public var before_m: Double, after_m: Double
}

public enum TurnLanes {
    public static let show_m = 250.0      // the lanes appear this far before the turn
    public static let block_m = 40.0      // the longest stretch painted
    public static let ahead_m = 7.0       // the stretch starts at least this far ahead of the car
    public static let shortest_m = 8.0    // and is dropped when less than this is left
    public static let approach_m = 30.0   // the corridor must be at least this long
    public static let lane_m = 20.0       // and every lane in it at least this long
    static let step_m = 3.0               // the length changes in steps, so the map is not repainted on every fix
    static let window = 60                // route points looked at on either side of a turn

    // MARK: the camera at a turn with lanes

    /// MapLibre's eye-to-centre distance: as close as `closest_m` so the lanes read large, and no closer than keeps the corner,
    /// `toStep_m` ahead, on the map below the cards (the car drawn `drop` lower than usual).
    public static let closest_m = 115.0, widest_m = 240.0, perMetre = 3.3, drop = 0.05
    public static func cameraDistance(toStep_m: Double) -> Double { min(max(perMetre * toStep_m, closest_m), widest_m) }

    /// The focal length of the map's camera as a share of the screen's height (a 30 degree field of view, up and down).
    public static let focal = 1.866

    /// How far ahead of the car the camera must look for the car to be drawn `share` of the screen's height below the view's centre.
    public static func centreAhead_m(share: Double, distance: Double, pitch: Double) -> Double {
        let c = cos(pitch * .pi / 180), s = sin(pitch * .pi / 180)
        return share * distance / (focal * c + share * s)
    }

    /// The lane data of maneuver `step`, if all of it is good: a left or right turn (not a slight one); two lanes or more in its turn:lanes,
    /// some for the turn and some not; every lane for the turn tagged with that direction; and a corridor built from those tags that has
    /// every lane, each reaching the stop line.
    public static func guide(route: Route, step: Int) -> TurnLaneGuide? {
        guard route.maneuvers.indices.contains(step) else { return nil }
        let m = route.maneuvers[step]
        guard ["turn", "end of road", "on_ramp"].contains(m.type), let side = side(m.modifier), let g = m.lane_guidance else { return nil }
        let n = g.lanes.count, use = g.lanes.filter(\.valid)
        let tags = [side, "sharp_\(side)", "slight_\(side)"]
        guard n >= 2, !use.isEmpty, use.count < n, use.allSatisfy({ $0.indications.contains(where: tags.contains) }),
              let cs = route.lane_corridors, let k = cs.firstIndex(where: { $0.maneuver_index == step && $0.kind == "turn" }) else { return nil }
        let c = cs[k]
        guard c.level == "full", c.approach_m >= approach_m, let stop = c.markings.first(where: { $0.type == "stop_line" })?.line else { return nil }
        let lanes = atStopLine(c, stop: stop, count: n)
        guard Set(lanes.map(\.index)) == Set(0..<n), lanes.allSatisfy({ length($0.centerline) >= lane_m }) else { return nil }
        let longest = lanes.map { length($0.centerline) }.max() ?? 0
        return TurnLaneGuide(maneuverIndex: step, corridorIndex: k, setback_m: min(max(c.approach_m - longest, 0), 30))
    }

    /// The stretch to paint with the car `toStep_m` before the maneuver; nil once the car is too close for it to be ahead.
    public static func block(route: Route, guide: TurnLaneGuide, toStep_m: Double) -> TurnLaneBlock? {
        guard let cs = route.lane_corridors, cs.indices.contains(guide.corridorIndex), route.maneuvers.indices.contains(guide.maneuverIndex),
              let g = route.maneuvers[guide.maneuverIndex].lane_guidance, let stop = cs[guide.corridorIndex].markings.first(where: { $0.type == "stop_line" })?.line else { return nil }
        let c = cs[guide.corridorIndex]
        let room = min(block_m, toStep_m - guide.setback_m - ahead_m)
        guard room >= shortest_m else { return nil }
        let len = max((room / step_m).rounded(.down) * step_m, shortest_m)
        let lanes = atStopLine(c, stop: stop, count: g.lanes.count)
        // Violet: the lanes to be in, the same ones as the header's chips and words. Where the next turn sets one of several turn
        // lanes apart, that one, and the rest a faint violet.
        let usable = { (l: CorridorLane) in g.lanes[l.index].valid }
        let best = { (l: CorridorLane) in g.lanes[l.index].valid && g.lanes[l.index].preferred }
        let targets = lanes.filter(best).map { last($0.centerline, len) }
        let also = lanes.filter { usable($0) && !best($0) }.map { last($0.centerline, len) }
        var marks = c.markings.filter { ["edge", "lane_line", "split_line"].contains($0.type) && $0.line.last.map { distance($0, to: stop) < 8 } == true }
            .map { TurnLaneBlock.Mark(line: last($0.line, len), dashed: $0.style == "dashed", yellow: $0.color == "yellow") }
        marks.append(.init(line: stop, dashed: false, yellow: false))
        let arrows = c.arrows.filter { $0.distance_before_m <= guide.setback_m + len - 3 }
        var path: [[Double]] = [], approach: [[Double]] = [], cut: TurnLaneCut?
        let round = targets.count == 1 ? intoRoad(targets[0], route: route, maneuver: guide.maneuverIndex) : []
        let geo = route.geometry.coordinates, i = route.maneuvers[guide.maneuverIndex].geometry_index
        if !round.isEmpty, targets[0].count > 1 {
            let behind = Array(geo[max(0, i - window)...i]), lane = targets[0]
            // The route line is followed until `join_m` before the lanes, then the join takes that long to reach the lane, so the
            // move across is gentle. Closer than that it leaves at the car and reaches the lane further along it, `settled_m`
            // before the stop line at the latest.
            let starts = metresFromEnd(lane[0], behind), latest = starts - length(lane) + settled_m
            let leaves = min(toStep_m, starts + join_m), meets = max(min(starts, leaves - join_m), min(latest, starts))
            let rest = last(lane, max(length(lane) - (starts - meets), 1))
            let join = sideways(from: last(behind, leaves)[0], to: rest[0], along: rest[1])
            approach = join + rest
            path = approach + round.dropFirst(lane.count)
            cut = TurnLaneCut(index: i, before_m: leaves, after_m: min(length(Array(geo[i..<min(geo.count, i + window)])), intoRoad_m))
        }
        return TurnLaneBlock(length_m: len, lanes: lanes.filter { !usable($0) }.map { last($0.centerline, len) }, targets: targets, also: also, marks: marks,
                             arrows: arrows, path: path, approach: approach, cut: cut)
    }

    static let intoRoad_m = 30.0, join_m = 30.0, settled_m = 4.0, past_m = 6.0

    /// The points of a short S from `a` to (not including) `b`: forwards evenly, sideways by a smoothstep. `next` gives the way
    /// the lane runs from `b`.
    static func sideways(from a: [Double], to b: [Double], along next: [Double]) -> [[Double]] {
        let k = cos(b[1] * .pi / 180) * 111_195
        func xy(_ p: [Double]) -> SIMD2<Double> { SIMD2((p[0] - b[0]) * k, (p[1] - b[1]) * 111_195) }
        var dir = xy(next)
        let l = (dir * dir).sum().squareRoot()
        guard l > 0 else { return [a] }
        dir /= l
        let start = xy(a), d = -start, forward = dir * (d * dir).sum(), side = d - forward
        return (0..<8).map { n in
            let t = Double(n) / 8, v = start + forward * t + side * (t * t * (3 - 2 * t))
            return [b[0] + v.x / k, b[1] + v.y / 111_195]
        }
    }

    /// How far back from a line's end its point nearest `p` lies.
    static func metresFromEnd(_ p: [Double], _ line: [[Double]]) -> Double {
        let k = cos(p[1] * .pi / 180) * 111_195
        func xy(_ q: [Double]) -> SIMD2<Double> { SIMD2((q[0] - p[0]) * k, (q[1] - p[1]) * 111_195) }
        var best = (d: Double.infinity, at: 0.0), back = 0.0
        for i in stride(from: line.count - 1, to: 0, by: -1) {
            let s = xy(line[i]), e = xy(line[i - 1]) - s, l2 = (e * e).sum()
            let t = l2 > 0 ? min(max(-(s * e).sum() / l2, 0), 1) : 0
            let v = s + e * t, d = (v * v).sum().squareRoot()
            if d < best.d { best = (d, back + t * l2.squareRoot()) }
            back += l2.squareRoot()
        }
        return best.at
    }

    static func side(_ modifier: String?) -> String? {
        switch modifier { case "left", "sharp_left": "left"; case "right", "sharp_right": "right"; default: nil }
    }

    /// The approach lanes that reach the stop line (a lane that ends before it is not one to choose).
    static func atStopLine(_ c: LaneCorridor, stop: [[Double]], count: Int) -> [CorridorLane] {
        c.lanes.filter { $0.branch == "approach" && (0..<count).contains($0.index) && $0.centerline.count > 1
            && distance($0.centerline[$0.centerline.count - 1], to: stop) < 3 }
    }

    /// The lane's centre line, on round the corner to 30 m along the road taken: a curve whose corner is where the lane, carried straight
    /// on, meets the line of that road. The curve joins the road far enough past the corner: a lane on the inside of a sharp turn
    /// meets it well before the maneuver point, and a curve aimed at the point there drew a loop. Empty when the route has no 15 m
    /// after the turn.
    static func intoRoad(_ lane: [[Double]], route: Route, maneuver: Int) -> [[Double]] {
        let geo = route.geometry.coordinates, i = route.maneuvers[maneuver].geometry_index
        guard lane.count > 1, geo.indices.contains(i), i + 1 < geo.count else { return [] }
        let after = Array(geo[i..<min(geo.count, i + window)]), far = min(length(after), intoRoad_m)  // not the whole rest of the route, every fix
        guard far >= 15 else { return [] }
        let start = lane[lane.count - 1], before = lane[lane.count - 2], out = point(after, at: 12), end = point(after, at: far)
        let k = cos(start[1] * .pi / 180) * 111_195
        func xy(_ p: [Double]) -> SIMD2<Double> { SIMD2((p[0] - start[0]) * k, (p[1] - start[1]) * 111_195) }
        var dir = xy(start) - xy(before)
        let l = (dir * dir).sum().squareRoot()
        guard l > 0 else { return [] }
        dir /= l
        // How far on the lane meets the road taken; where the two run nearly the same way, how far on it passes the maneuver point.
        let a = xy(out), road = xy(end) - a, len = (road * road).sum().squareRoot()
        let way = len > 0 ? road / len : dir
        let cross = dir.x * way.y - dir.y * way.x
        let meets = abs(cross) > 0.3 ? (a.x * way.y - a.y * way.x) / cross : (xy(geo[i]) * dir).sum()
        let corner = dir * min(max(meets, 3), 30)
        var join = 12.0
        while join + 3 < far, ((xy(point(after, at: join)) - corner) * way).sum() < past_m { join += 3 }
        let p2 = xy(point(after, at: join))
        let curve = (0...12).map { n -> [Double] in
            let t = Double(n) / 12, a = corner * (2 * t * (1 - t)), b = p2 * (t * t), v = a + b
            return [start[0] + v.x / k, start[1] + v.y / 111_195]
        }
        return lane + curve.dropFirst() + [end]
    }

    // MARK: lines ([lon, lat] points)

    static func meters(_ a: [Double], _ b: [Double]) -> Double {
        let k = cos(a[1] * .pi / 180)
        return 111_195 * hypot((b[0] - a[0]) * k, b[1] - a[1])
    }

    public static func length(_ line: [[Double]]) -> Double { zip(line, line.dropFirst()).reduce(0) { $0 + meters($1.0, $1.1) } }

    /// The point `m` metres along the line.
    static func point(_ line: [[Double]], at m: Double) -> [Double] {
        var left = m
        for (a, b) in zip(line, line.dropFirst()) {
            let d = meters(a, b)
            if d >= left, d > 0 { return [a[0] + (b[0] - a[0]) * left / d, a[1] + (b[1] - a[1]) * left / d] }
            left -= d
        }
        return line.last ?? [0, 0]
    }

    /// The last `m` metres of a line.
    static func last(_ line: [[Double]], _ m: Double) -> [[Double]] {
        let total = length(line)
        guard total > m, line.count > 1 else { return line }
        var out = [point(line, at: total - m)], along = 0.0
        for i in 1..<line.count {
            along += meters(line[i - 1], line[i])
            if along > total - m { out.append(line[i]) }
        }
        return out
    }

    /// Metres from a point to the nearest point of a line.
    static func distance(_ p: [Double], to line: [[Double]]) -> Double {
        let k = cos(p[1] * .pi / 180) * 111_195
        func xy(_ q: [Double]) -> SIMD2<Double> { SIMD2((q[0] - p[0]) * k, (q[1] - p[1]) * 111_195) }
        var best = Double.infinity
        for (a, b) in zip(line, line.dropFirst()) {
            let s = xy(a), d = xy(b) - s, l2 = (d * d).sum()
            let t = l2 > 0 ? min(max(-(s * d).sum() / l2, 0), 1) : 0
            let v = s + d * t
            best = min(best, (v * v).sum().squareRoot())
        }
        return best
    }
}

/// Mapped pedestrian crossings the route runs over. The map tiles say where a crossing is, not whether it is painted.
public enum Crosswalk {
    public static let around_m = 30.0

    /// The route from `around_m` before maneuver `step` to `around_m` after it, [lon, lat].
    public static func path(route: Route, step: Int) -> [[Double]] {
        guard route.maneuvers.indices.contains(step) else { return [] }
        let geo = route.geometry.coordinates, i = route.maneuvers[step].geometry_index
        guard geo.indices.contains(i) else { return [] }
        let before = Array(TurnLanes.last(Array(geo[max(0, i - TurnLanes.window)...i]), around_m)), after = Array(geo[i..<min(geo.count, i + TurnLanes.window)])
        let far = min(TurnLanes.length(after), around_m)
        var tail = [geo[i]], along = 0.0
        for k in after.indices.dropFirst() {
            along += TurnLanes.meters(after[k - 1], after[k])
            if along < far { tail.append(after[k]) }
        }
        tail.append(TurnLanes.point(after, at: far))
        return before + tail.dropFirst()
    }

    /// True when one of `crossings` crosses `path`.
    public static func onPath(_ crossings: [[[Double]]], path: [[Double]]) -> Bool {
        func side(_ a: [Double], _ b: [Double], _ p: [Double]) -> Double { (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]) }
        for c in crossings {
            for (a, b) in zip(c, c.dropFirst()) {
                for (p, q) in zip(path, path.dropFirst()) where side(a, b, p) * side(a, b, q) <= 0 && side(p, q, a) * side(p, q, b) <= 0
                    && (side(a, b, p) != 0 || side(a, b, q) != 0) { return true }
            }
        }
        return false
    }
}
