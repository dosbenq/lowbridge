import LowbridgeEngine

/// The turn ahead and the one after it, for the driving screen: a driver who has just turned, or is about to, can always see what
/// comes next. A road changing its name ("continue") is not a turn, so it is never shown in place of one. Pure functions, tested here;
/// ManeuverCard.swift draws them.
public struct NextTurns: Equatable {
    public var index: Int          // the maneuver the header shows
    public var toTurn_m: Double
    public var then: Then?         // the one after it; nil on the way to the end of the trip or a stop

    public struct Then: Equatable {
        public var index: Int
        public var gap_m: Double   // from the turn shown to this one
        public var words: String   // short enough for one line: "Left on Oak Street"
        public var close: Bool     // so soon after that both have to be planned together
        public var rightAway: Bool { gap_m < NextTurns.rightAwayWithin_m }
    }

    public static let closeWithin_m = 400.0, rightAwayWithin_m = 60.0

    /// `step`, `toStep_m`: as `GuidanceProgress`. `endIsDestination`: false while only the first stretch of a long trip is planned,
    /// whose last point is not where the driver is going.
    public static func of(_ ms: [Maneuver], step: Int, toStep_m: Double, endIsDestination: Bool = true) -> NextTurns? {
        guard !ms.isEmpty else { return nil }
        let upcoming = min(max(step, 0), ms.count - 1)
        let i = VoicePrompt.spokenStep(ms, from: upcoming)
        let d = toStep_m + ms[upcoming..<i].reduce(0) { $0 + $1.distance_m }
        var out = NextTurns(index: i, toTurn_m: d, then: nil)
        guard !["arrive", "arrive_waypoint"].contains(ms[i].type), i + 1 < ms.count else { return out }
        let j = VoicePrompt.spokenStep(ms, from: i + 1)
        guard ms[j].type != "arrive" || endIsDestination else { return out }
        let gap = ms[i..<j].reduce(0) { $0 + $1.distance_m }
        out.then = Then(index: j, gap_m: gap, words: words(ms, j), close: gap <= closeWithin_m)
        return out
    }

    /// The way and the road in a few words. The arrow beside them shows the way too; the words are for a driver who is not sure of it.
    public static func words(_ ms: [Maneuver], _ i: Int) -> String {
        let m = ms[i], mod = m.modifier ?? "", side = mod.hasSuffix("left") ? "left" : "right"
        let road = RoadName.onCard(m.road)
        let on = road.isEmpty ? "" : " on \(road)"
        switch m.type {
        case "arrive": return "Your destination"
        case "arrive_waypoint": return "Stop \(stopNumber(ms, i))"
        case "u_turn": return "U-turn" + on
        case "turn":
            let way = mod.hasPrefix("slight") ? "Bear \(side)" : mod.hasPrefix("sharp") ? "Sharp \(side)" : side.prefix(1).uppercased() + side.dropFirst()
            return way + on
        case "keep", "fork": return m.exit_ref.isEmpty ? "Keep \(side)" + on : "Keep \(side), exit \(m.exit_ref)"
        case "off_ramp": return m.exit_ref.isEmpty ? "Take the exit" + (road.isEmpty ? "" : " to \(road)") : "Exit \(m.exit_ref)"
        case "on_ramp": return mod.contains("left") || mod.contains("right") ? "Ramp on the \(side)" : "Take the ramp"
        case "merge": return "Merge" + (road.isEmpty ? "" : " onto \(road)")
        case "roundabout": return (m.roundabout_exit ?? 0) > 0 ? "Roundabout, exit \(m.roundabout_exit!)" : "Roundabout"
        default: return VoicePrompt.directionOnly(m.instruction)
        }
    }

    /// The same words for a row that wraps: a road number keeps its direction and the slash after it, so "I-90 W / I-94 W" never
    /// breaks between "I-90" and "W".
    public static func wrapping(_ words: String) -> String {
        var out = "", last = ""
        for w in words.split(separator: " ").map(String.init) {
            let held = w == "/" || (["N", "S", "E", "W"].contains(w) && last.contains(where: \.isNumber))
            out += out.isEmpty ? w : (held ? "\u{00a0}" : " ") + w
            last = w
        }
        return out
    }

    /// The stop's number in the trip (#121).
    static func stopNumber(_ ms: [Maneuver], _ i: Int) -> Int { ms[i].waypoint_number ?? ms[...i].filter { $0.type == "arrive_waypoint" }.count }
}
