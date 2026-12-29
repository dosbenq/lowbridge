// The driving header's lane line: one thing about lanes at a time. A lane to get out of (it leaves or ends while the route goes
// straight on) comes first, then the painted lanes of the next turn or exit, then the side to turn from where the map has no
// painted lanes, then only the side to move to after the turn. Pure logic; `LaneCueRow` in the app draws it.
import Foundation
import LowbridgeEngine

public struct LaneCue: Equatable {
    /// What the driver does about one lane: be in it, may use it, leave it alone, get out of it, or probably be in it (no painted
    /// lane data: the side comes from the rules of the road).
    public enum Use: Equatable { case take, also, other, avoid, likely }
    public struct Cell: Equatable {
        public var indications: [String]    // empty: the map does not say what the lane does
        public var active: String?
        public var use: Use
        public init(_ indications: [String], _ use: Use, active: String? = nil) { (self.indications, self.use, self.active) = (indications, use, active) }
    }
    public var cells: [Cell]                // left to right; empty when there are only words
    public var words: String?
    public var detail: String?
    public var warns = false                // a lane to get out of
    /// Said once by the voice, keyed by `key`, when the place is `say_m` near. Nil where the turn prompt already names the lane.
    public var spoken: String? = nil
    public var key = ""
    public var away_m = 0.0                 // to the place the cue is about
    public var say_m = 0.0

    public static let show_m = 805.0        // painted and likely lanes, as before: half a mile
    public static let afterShow_m = 400.0
    static let trapShow_m = 300.0, trapShow_s = 18.0
    static let trapSay_m = 200.0, trapSay_s = 12.0
    static let adviceSay_m = 250.0, adviceSay_s = 15.0

    static func of(route: Route, step: Int, toStep_m d: Double, trap: (LaneTrap, ahead_m: Double)?, speed_mps: Double) -> LaneCue? {
        guard route.maneuvers.indices.contains(step) else { return nil }
        let m = route.maneuvers[step]
        if let t = trap, let c = leaving(t.0, ahead_m: t.ahead_m, m: m, toStep_m: d, speed_mps: speed_mps) { return c }
        let after = d <= afterShow_m ? m.lane_after.map { "After the turn, move \($0)" } : nil
        if d <= show_m, let g = m.lane_guidance {
            let cells = g.lanes.map { l in Cell(l.indications, l.preferred && l.valid ? .take : l.valid ? .also : .other, active: l.active_indication) }
            return LaneCue(cells: cells, words: LaneRow.phrase(g, type: m.type, modifier: m.modifier), detail: after)
        }
        if d <= show_m, let a = m.lane_advice {
            var c = advice(a, turn: m.type == "turn" || m.type == "end of road")
            c.detail = after ?? c.detail
            c.key = "advice \(step) \(m.instruction)"
            c.away_m = d
            c.say_m = max(adviceSay_m, speed_mps * adviceSay_s)
            return c
        }
        return after.map { LaneCue(cells: [], words: $0) }
    }

    /// The lane the map's lane count and the rules of the road point to, drawn as likely rather than painted. Nobody has seen
    /// paint there, so the words ask the driver to look and do not tell them that the lane exists.
    static func advice(_ a: LaneAdvice, turn: Bool) -> LaneCue {
        let count = min(a.lanes, 6), left = a.side == "left"
        var cells = (0..<count).map { _ in Cell([], .other) }
        if a.center_turn_lane {
            cells.insert(Cell(["left"], .likely, active: "left"), at: 0)
            return LaneCue(cells: cells, words: "Use the center turn lane if marked", detail: "Look for yellow lines on both its sides",
                           spoken: "Use the center turn lane, if one is marked.")
        }
        let i = left ? 0 : count - 1
        cells[i] = Cell([a.side], .likely, active: a.side)
        if turn {
            return LaneCue(cells: cells, words: "Look for a \(a.side)-turn lane", detail: "If there is none, use the \(a.side) lane",
                           spoken: "Look for a \(a.side) turn lane.")
        }
        return LaneCue(cells: cells, words: "Likely the \(a.side) lane", detail: "Check the signs and arrows",
                       spoken: "Likely the \(a.side) lane. Check the signs.")
    }

    private static func leaving(_ x: LaneTrap, ahead_m: Double, m: Maneuver, toStep_m d: Double, speed_mps: Double) -> LaneCue? {
        // only lanes that leave before the turn: at the turn itself the lane line says where to be. Where the turn's own cue would
        // send the driver into the lane that leaves first, the warning takes its place as soon as that cue would show.
        let near = ahead_m <= max(trapShow_m, speed_mps * trapShow_s) || (d <= show_m && laneSide(m) == x.side)
        guard near, ahead_m < d - 15, x.count < x.lanes.count else { return nil }
        let left = x.side == "left"
        let cells = x.lanes.indices.map { i in Cell(x.lanes[i], (left ? i < x.count : i >= x.lanes.count - x.count) ? .avoid : .also) }
        let which = x.count == 1 ? "the \(x.side) lane" : "the \(x.count) \(x.side) lanes"
        let ends = x.kind == "ends", one = x.count == 1
        // A turn or exit to that same side within half a mile after it: without "before your exit", "stay out of the right
        // lane" reads as the opposite of a right exit.
        let before = sideOfTurn(m) == x.side && d - ahead_m <= show_m
            ? "before your " + (m.type == "off_ramp" ? "exit" : m.type == "on_ramp" ? "ramp" : "\(x.side) turn") : nil
        let happens = ends ? "\(one ? "It ends" : "They end")" : "\(one ? "It turns" : "They turn") off"
        return LaneCue(cells: cells, words: "Stay out of \(which)", detail: "\(happens) \(before ?? "ahead")",
                       warns: true,
                       spoken: ends ? "\(which.prefix(1).uppercased() + which.dropFirst()) \(one ? "ends" : "end") \(before ?? "ahead")."
                                    : "Stay out of \(which). \(happens) \(before ?? "ahead").",
                       key: "trap \(Int(x.distance_m)) \(x.side)", away_m: ahead_m, say_m: max(trapSay_m, speed_mps * trapSay_s))
    }

    /// The side the turn's lane cue points the driver to: the painted lanes' side, else the side from the rules of the road.
    private static func laneSide(_ m: Maneuver) -> String? {
        guard let g = m.lane_guidance else { return m.lane_advice?.side }
        return VoicePrompt.lanes(g).flatMap { l in ["left", "right"].first { l.contains($0) } }
    }

    private static func sideOfTurn(_ m: Maneuver) -> String? {
        guard ["turn", "end of road", "on_ramp", "off_ramp"].contains(m.type), let mod = m.modifier else { return nil }
        return mod.hasSuffix("left") ? "left" : mod.hasSuffix("right") ? "right" : nil
    }
}

/// The lane cues of one route, built once: where each lane that leaves or ends is, measured on the route line as
/// `GuidanceProgress.remaining_m` is (the engine's own metres drift from it on a long route).
public struct LaneCues {
    private let route: Route
    private let traps: [(trap: LaneTrap, toEnd_m: Double)]

    public init(route: Route) {
        self.route = route
        let c = route.geometry.coordinates
        var toEnd = [Double](repeating: 0, count: c.count)
        for i in stride(from: c.count - 2, through: 0, by: -1) {
            toEnd[i] = toEnd[i + 1] + RouteTracker.meters(GeoPoint(latitude: c[i][1], longitude: c[i][0]), GeoPoint(latitude: c[i + 1][1], longitude: c[i + 1][0]))
        }
        traps = (route.lane_traps ?? []).compactMap { t in toEnd.indices.contains(t.geometry_index) ? (t, toEnd[t.geometry_index]) : nil }
    }

    /// The sides with a lane that leaves or ends between the car and the turn `toStep_m` ahead: until it is past, neither the
    /// voice nor the lane move may send the driver to that side.
    public func trapSides(toStep_m d: Double, remaining_m: Double) -> Set<String> {
        Set(traps.filter { let ahead = remaining_m - $0.toEnd_m; return ahead > -5 && ahead < d - 15 && $0.trap.count < $0.trap.lanes.count }.map(\.trap.side))
    }

    /// `step` and `toStep_m`: the next turn that is spoken about and the distance to it.
    public func cue(step: Int, toStep_m: Double, remaining_m: Double, speed_mps: Double = 0) -> LaneCue? {
        let next = traps.first { remaining_m - $0.toEnd_m > -5 }
        return LaneCue.of(route: route, step: step, toStep_m: toStep_m, trap: next.map { ($0.trap, ahead_m: remaining_m - $0.toEnd_m) }, speed_mps: speed_mps)
    }
}

/// Says each lane cue once on a route.
public struct LaneCueVoice {
    private var route = -1
    private var said: Set<String> = []
    public init() {}
    /// The words to say now. `busy`: something else is being said, or a turn prompt is due; it is tried again on the next fix.
    public mutating func due(_ cue: LaneCue?, route: Int, busy: Bool) -> String? {
        if route != self.route { self.route = route; said = [] }
        guard let c = cue, let words = c.spoken, !busy, c.away_m <= c.say_m, !said.contains(c.key) else { return nil }
        said.insert(c.key)
        return words
    }
}
