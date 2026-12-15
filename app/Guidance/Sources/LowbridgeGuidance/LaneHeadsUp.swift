import LowbridgeEngine

/// The next lane moment ahead of the driver (LB-072, concept UI-7): what the cruise card says about it, and whether the
/// lane stage has begun. Pure logic; the views (`ManeuverCard`, `RouteSheet`) only draw what this says.
public struct LaneHeadsUp: Equatable {
    public var number: Int          // 1-based position in `route.lane_moments`: the pin number on the map and in the sheet
    public var moment: LaneMoment
    public var distance_m: Double   // from the driver to the moment's maneuver
    /// The driver is within the moment's `start_before_m`: the lane stage (or, below 80% confidence, the spoken lane) owns the card.
    public var inStage: Bool

    /// Further than this the heads-up is not worth a line (the card already shows the next maneuver).
    public static let lookahead_m = 8000.0

    /// `distanceBefore[k]` is maneuver k's `distance_before_m`; `step` the upcoming maneuver, `toStep_m` the distance to it.
    /// Returns the first moment at or after `step`, or nil when none is within `lookahead_m`.
    public static func next(moments: [LaneMoment], distanceBefore: [Double], step: Int, toStep_m: Double) -> LaneHeadsUp? {
        for (i, m) in moments.enumerated() where m.maneuver_index >= step && m.maneuver_index < distanceBefore.count {
            var d = toStep_m
            if m.maneuver_index > step { d += distanceBefore[(step + 1)...m.maneuver_index].reduce(0, +) }
            guard d <= lookahead_m else { return nil }
            return LaneHeadsUp(number: i + 1, moment: m, distance_m: d, inStage: d <= m.start_before_m)
        }
        return nil
    }

    public static func next(route: Route, step: Int, toStep_m: Double) -> LaneHeadsUp? {
        guard let moments = route.lane_moments, !moments.isEmpty else { return nil }
        return next(moments: moments, distanceBefore: route.maneuvers.map(\.distance_before_m), step: step, toStep_m: toStep_m)
    }
}
