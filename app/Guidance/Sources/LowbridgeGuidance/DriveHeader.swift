import Foundation
import LowbridgeEngine

// The words of the driving header (the Inlay design): the lane line under the turn, and the one "Look for" line. Pure functions of what
// the route already carries, so they are tested here; the app draws them (ManeuverCard.swift).

/// "Right turn lane", "Keep right": the lanes to use in words, from the maneuver's map lane data (`lane_guidance`, lanes left to right).
public enum LaneRow {
    /// nil when there is nothing to choose (no lane is marked for the maneuver, or every lane is and none is preferred) or the
    /// marked lanes are not side by side. Where several lanes make the turn and the next one sets one apart (`preferred`), the
    /// words name it, as the voice does.
    public static func phrase(_ g: LaneGuidance, type: String, modifier: String?) -> String? {
        let n = g.lanes.count, use = g.lanes.indices.filter { g.lanes[$0].valid }
        guard let first = use.first, let last = use.last, last - first == use.count - 1 else { return nil }
        let k = use.count, best = use.filter { g.lanes[$0].preferred }
        let pick = k > 1 && best.count == 1 ? best[0] == first ? "left" : best[0] == last ? "right" : nil : nil
        guard k < n else { return pick.map { "Take the \($0) lane" } }
        if let side = last == n - 1 ? "right" : first == 0 ? "left" : nil {
            let turning = ["turn", "end of road", "on_ramp"].contains(type) && (modifier ?? "").hasSuffix(side)
            if turning, use.allSatisfy({ i in g.lanes[i].indications.allSatisfy { $0.hasSuffix(side) } }) {
                if let pick { return "Take the \(pick) of the \(k) \(side) turn lanes" }
                return "\(side.capitalized) turn lane\(k == 1 ? "" : "s")"
            }
            if let pick { return "Take the \(pick) of the \(k) \(type == "off_ramp" ? "exit" : side) lanes" }
            if ["off_ramp", "fork", "keep"].contains(type) { return "Keep \(side)" }
            return k == 1 ? "Use the \(side) lane" : "Use the \(side) \(k) lanes"
        }
        if let pick { return "Take the \(pick) of lanes \(first + 1) to \(last + 1)" }
        if k > 1 { return "Use lanes \(first + 1) to \(last + 1) of \(n)" }
        // one lane in from the sides: counted from the nearer one
        let fromRight = n - 1 - first
        if n == 3 { return "Use the middle lane" }
        let ordinals = ["", "second", "third", "fourth", "fifth"]
        let (i, side) = fromRight < first ? (fromRight, "right") : (first, "left")
        return ordinals.indices.contains(i) ? "Use the \(ordinals[i]) lane from the \(side)" : "Use lane \(first + 1) of \(n)"
    }
}

/// The words after "Look for" at a turn that has no picture card. It asks for one thing to observe, from the maneuver, its exit number and
/// the signs the map has there (`DriveMoment`, the same reading `CoachScript` gives a coached driver). It never says it is safe to go, and
/// names nothing the map does not have: a crosswalk only where the map has a crossing the route runs over (`Crosswalk`). The words assume
/// traffic on the right.
public enum LookLine {
    public static let turnWithin_m = 150.0, exitWithin_m = 400.0

    public static func text(_ m: DriveMoment, crosswalk: Bool = false) -> String? {
        let people = crosswalk ? "people in the crosswalk" : "people"
        switch m.kind {
        case .turn:
            if m.slight || m.side == .both { return nil }
            switch m.control {
            case .stop: return "cars both ways at the stop sign"
            case .allWay: return "who stopped first at the all-way stop"
            default: break
            }
            if m.side == .right { return "\(people), then cars from the left" }
            return m.endOfRoad ? "cars both ways, then \(people)" : "oncoming cars, then \(people)"
        case .uTurn: return "a No U-Turn sign, then oncoming cars"
        case .roundabout: return "cars already in the circle, from the left"
        case .exit: return m.exitNumber.isEmpty ? nil : "the Exit \(m.exitNumber) sign"
        default: return nil
        }
    }

    /// The line for the maneuver `step`, `toStep_m` ahead: nil while it is still far off.
    public static func text(moments: [DriveMoment], step: Int, toStep_m: Double, crosswalk: Bool = false) -> String? {
        guard let m = moments.first(where: { $0.step == step }), toStep_m <= (m.kind == .exit ? exitWithin_m : turnWithin_m) else { return nil }
        return text(m, crosswalk: crosswalk)
    }
}
