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
