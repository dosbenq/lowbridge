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
    /// A turn to the trap's own side this soon after it: the driver is told to move over after the lane has left.
    static let turnAfterTrap_m = 250.0

    /// `step` and `toStep_m`: the next turn that is spoken about and the distance to it. `traveled_m`: from the route start.
    public static func of(route: Route, step: Int, toStep_m d: Double, traveled_m t: Double, speed_mps: Double = 0) -> LaneCue? {
        guard route.maneuvers.indices.contains(step) else { return nil }
        let m = route.maneuvers[step]
        if let c = trap(route: route, m: m, toStep_m: d, traveled_m: t, speed_mps: speed_mps) { return c }
        let after = d <= afterShow_m ? m.lane_after.map { "After the turn, move \($0)" } : nil
        if d <= show_m, let g = m.lane_guidance {
            let cells = g.lanes.map { l in Cell(l.indications, l.preferred && l.valid ? .take : l.valid ? .also : .other, active: l.active_indication) }
            return LaneCue(cells: cells, words: LaneRow.phrase(g, type: m.type, modifier: m.modifier), detail: after)
        }
        if d <= show_m, let a = m.lane_advice {
            var c = advice(a)
            c.detail = after ?? c.detail
            c.key = "advice \(step) \(m.instruction)"
            c.away_m = d
            c.say_m = max(adviceSay_m, speed_mps * adviceSay_s)
            return c
        }
        return after.map { LaneCue(cells: [], words: $0) }
    }

    /// The lane the map's lane count and the rules of the road point to, drawn as likely rather than painted.
    static func advice(_ a: LaneAdvice) -> LaneCue {
        let count = min(a.lanes, 6), left = a.side == "left"
        var cells = (0..<count).map { _ in Cell([], .other) }
        if a.center_turn_lane {
            cells.insert(Cell(["left"], .likely, active: "left"), at: 0)
            return LaneCue(cells: cells, words: "Turn from the center lane", detail: "Look for yellow lines on both its sides",
                           spoken: "Turn from the center turn lane, if there is one painted.")
        }
        let i = left ? 0 : count - 1
        cells[i] = Cell([a.side], .likely, active: a.side)
        return LaneCue(cells: cells, words: "Get in the \(a.side) lane", detail: "Check the arrows on the road", spoken: "Get in the \(a.side) lane.")
    }

    private static func trap(route: Route, m: Maneuver, toStep_m d: Double, traveled_m t: Double, speed_mps: Double) -> LaneCue? {
        let show = max(trapShow_m, speed_mps * trapShow_s)
        // only lanes that leave before the turn: at the turn itself the lane line says where to be
        guard let x = (route.lane_traps ?? []).first(where: { $0.distance_m > t - 5 }), x.distance_m - t <= show,
              x.distance_m < t + d - 15, x.count < x.lanes.count else { return nil }
        let left = x.side == "left"
        let cells = x.lanes.indices.map { i in Cell(x.lanes[i], (left ? i < x.count : i >= x.lanes.count - x.count) ? .avoid : .also) }
        let which = x.count == 1 ? "the \(x.side) lane" : "the \(x.count) \(x.side) lanes"
        let ends = x.kind == "ends", one = x.count == 1
        let happens = ends ? "\(one ? "It ends" : "They end") ahead" : "\(one ? "It turns" : "They turn") off ahead"
        let side = sideOfTurn(m)
        let turnSoon = side == x.side && t + d - x.distance_m <= turnAfterTrap_m
        return LaneCue(cells: cells, words: "Stay out of \(which)", detail: turnSoon ? "\(happens), before your \(x.side) turn" : happens,
                       warns: true,
                       spoken: ends ? "\(which.prefix(1).uppercased() + which.dropFirst()) \(one ? "ends" : "end") ahead."
                                    : "Stay out of \(which). \(one ? "It turns" : "They turn") off ahead.",
                       key: "trap \(Int(x.distance_m)) \(x.side)", away_m: x.distance_m - t, say_m: max(trapSay_m, speed_mps * trapSay_s))
    }

    private static func sideOfTurn(_ m: Maneuver) -> String? {
        guard ["turn", "end of road", "on_ramp", "off_ramp"].contains(m.type), let mod = m.modifier else { return nil }
        return mod.hasSuffix("left") ? "left" : mod.hasSuffix("right") ? "right" : nil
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
