// Lane stage timing (LB-068, concept UI-3): when the map switches to the low lane camera with lanes drawn, and when it
// eases back. Pure logic, so it is tested here; the app draws the layers and moves the camera (LaneStageLayers.swift).
import Foundation
import LowbridgeEngine

/// The lane moment the car is in, as the map should show it.
public struct LaneStageState: Equatable {
    public var maneuverIndex: Int
    public var corridorIndex: Int  // into `route.lane_corridors`
    public var phrase: String      // `lane_moments[].phrase`, shown whether lanes are drawn or not
    /// True: draw the lanes and use the lane camera. False: the estimate is under 80% (or unknown): no lanes, normal
    /// navigation camera, the route line keeps the road and ramp curve, the card still says `phrase`.
    public var showLanes: Bool
}

/// Finds the lane stage for a position along the route. A stage covers one freeway exit or fork that has a lane moment
/// (so `lane_guidance`) and a lane corridor: from 0.5 mi (805 m) before it, cut short where the corridor starts later,
/// until 150 m after it. City turns and `count_only` corridors get no stage yet (concept: exits and forks first).
public struct LaneStagePlanner {
    public static let before_m = laneMomentWindowM  // 805 m
    public static let after_m = 150.0

    struct Window { var from_m, to_m: Double; var state: LaneStageState; var moment: LaneMoment }
    let windows: [Window]
    public let length_m: Double  // route line length, the same measure as `GuidanceProgress.remaining_m`

    public init(route: Route) {
        let c = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        var along = [0.0]
        for i in c.indices.dropFirst() { along.append(along[i - 1] + RouteTracker.meters(c[i - 1], c[i])) }
        length_m = along.last ?? 0
        let corridors = route.lane_corridors ?? []
        windows = (route.lane_moments ?? []).compactMap { m in
            guard let k = corridors.firstIndex(where: { $0.maneuver_index == m.maneuver_index && $0.kind != "turn" }),
                  route.maneuvers.indices.contains(m.maneuver_index) else { return nil }
            let at = along[min(max(route.maneuvers[m.maneuver_index].geometry_index, 0), along.count - 1)]
            let cor = corridors[k]
            return Window(from_m: at - min(Self.before_m, cor.approach_m), to_m: at + Self.after_m,
                          state: LaneStageState(maneuverIndex: m.maneuver_index, corridorIndex: k, phrase: m.phrase, showLanes: false),
                          moment: m)
        }
    }

    /// The stage at `remaining_m` (from `GuidanceProgress`), nil outside every window. `confidence` is the lane estimate
    /// (LB-069), nil when unknown; `laneDisplay` (LB-067's 80% rule) decides whether lanes are drawn.
    public func state(remaining_m: Double, confidence: Double?) -> LaneStageState? {
        let d = length_m - remaining_m
        // Back-to-back moments overlap: the later one takes over once its window starts.
        guard let w = windows.last(where: { d >= $0.from_m && d <= $0.to_m }) else { return nil }
        var s = w.state
        if case .lanes = laneDisplay(w.moment, confidence: confidence) { s.showLanes = true }
        return s
    }

    public var isEmpty: Bool { windows.isEmpty }
}

/// The 0...1 blend between the cruise camera and the lane stage. It moves toward its target at a steady rate, so a stage
/// eases in and out over `seconds` (2 s, concept doc) whenever it starts, ends, or the estimate crosses 80%;
/// `value` is that progress through a smoothstep.
public struct LaneStageMix: Equatable {
    public static let seconds = 2.0
    public private(set) var progress = 0.0
    public init() {}

    public var value: Double { progress * progress * (3 - 2 * progress) }

    /// Advances by `dt` toward 1 (`on`) or 0, and returns the new value.
    @discardableResult
    public mutating func advance(on: Bool, dt: Double) -> Double {
        let step = max(dt, 0) / Self.seconds
        progress = on ? min(1, progress + step) : max(0, progress - step)
        return value
    }

    /// The value `dt` from now, without moving.
    public func peek(on: Bool, dt: Double) -> Double { var m = self; return m.advance(on: on, dt: dt) }
}

/// "Move 2 lanes right" and the path into the lane to be in (concept UI-3, "you vs target"). Only ever from a lane estimate
/// that passed the 80% rule: with no lane known there is no hint and no path.
public enum LaneMove {
    /// Lanes to move: positive is right, negative left. Nil when the lane is unknown or already one to be in.
    /// `current` counts from the left among `laneCount` lanes. Before a lane on the left has started the numbering does not
    /// match the junction's, so then there is no hint (lanes added on the right keep the numbering).
    public static func lanes(current: Int?, laneCount: Int, moment: LaneMoment) -> Int? {
        guard let c = current, laneCount == moment.lane_count || moment.side == "right",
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
