import Foundation

/// Road signs and signals drawn on the map while driving (LB-099), and the distance to the next traffic light.
/// Pure functions of the route's warnings (`RoadWarnings.all`), so they run in the Linux tests. OSM has no live signal
/// timing, so nothing here counts down to green: only where a signal is.
public enum MapSigns {
    /// Kinds drawn as map icons. Vehicle limits stay in the chip and the route sheet (they are not roadside signs to read).
    public static let kinds: Set<RoadWarning.Kind> = [.stop, .giveWay, .signals, .railCrossing, .speedCamera, .policeSeen, .roadReport, .schoolZone, .hazard, .calming]
    /// Only the route ahead: this far past the car.
    public static let ahead_m = 2000.0
    /// At most this many icons at once, and no two closer than `spacing_m` along the route (the more important one wins).
    public static let maxIcons = 8, spacing_m = 60.0
    /// The "Traffic light in 300 ft" pill shows for a signal this close.
    public static let signalPill_m = 1000.0

    public static func priority(_ k: RoadWarning.Kind) -> Int {
        switch k {
        case .signals: 6
        case .stop: 5
        case .giveWay: 4
        case .railCrossing: 4
        case .schoolZone: 3
        case .speedCamera, .policeSeen: 3
        case .hazard, .roadReport: 2
        default: 1
        }
    }

    /// The icons for this fix, nearest first. In the lane stage only cameras and police spots (the lane cue and lane markers
    /// own the road there).
    public static func visible(_ ws: [RoadWarning], traveled_m t: Double, laneStage: Bool) -> [RoadWarning] {
        let cands = ws.filter { kinds.contains($0.kind) && (!laneStage || $0.kind.isEnforcement) && $0.at_m - t >= -10 && $0.at_m - t <= ahead_m }
            .sorted { ($0.at_m - t) < ($1.at_m - t) }
        // Greedy by importance so a stop sign is not hidden by a speed table next to it.
        var kept: [RoadWarning] = []
        for w in cands.sorted(by: { (priority($0.kind), -$0.at_m) > (priority($1.kind), -$1.at_m) }) {
            if kept.count >= maxIcons { break }
            if kept.contains(where: { abs($0.at_m - w.at_m) < spacing_m }) { continue }
            kept.append(w)
        }
        return kept.sorted { $0.at_m < $1.at_m }
    }

    /// The next traffic signal ahead and its distance, for "Traffic light in 300 ft". nil in the lane stage, when none
    /// is within `signalPill_m`, or when the chip already shows it (`chip`), so the same light is not said twice.
    public static func nextSignal(_ ws: [RoadWarning], traveled_m t: Double, laneStage: Bool, chip: RoadWarning?) -> (warning: RoadWarning, distance_m: Double)? {
        guard !laneStage else { return nil }
        guard let w = ws.first(where: { $0.kind == .signals && $0.at_m - t >= -10 }) else { return nil }
        let d = max(w.at_m - t, 0)
        guard d <= signalPill_m, chip?.kind != .signals || chip?.placeKey != w.placeKey else { return nil }
        return (w, d)
    }
}
