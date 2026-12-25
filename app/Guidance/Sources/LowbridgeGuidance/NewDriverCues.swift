import Foundation

/// ND-1: how much coaching the driver wants (Settings). Proficient is the default and changes nothing.
public enum DriverLevel: String, CaseIterable, Equatable {
    case proficient, newToUS, beginner
    public var title: String { switch self { case .proficient: "Proficient"; case .newToUS: "New to US driving"; case .beginner: "Beginner" } }
    public var blurb: String {
        switch self {
        case .proficient: "No coaching."
        case .newToUS: "I can drive, but not in the US. Short spoken reminders for US road rules."
        case .beginner: "I am learning to drive. The same reminders, plus a look at the tricky parts before and after a drive."
        }
    }
    public var coaches: Bool { self != .proficient }
}

/// ND-2: the coaching lines of docs/product/new-driver-cues.md, word for word. Pure functions of plain values.
/// Rules every line keeps (tests check them): 8 words or fewer, never says it is safe or clear to go.
public enum Coaching {
    public static let maxWords = 8

    /// The line for the upcoming maneuver (script situations 1, 1b, 3, 7, 8, 9), or nil when it needs no coaching.
    /// `type` and `modifier` are the engine's own names ("off_ramp", "sharp_right"): a name spelled any other way is not coached.
    /// `signal`: a traffic signal at the turn (the map knows signals). `inNYC`: the turn is in New York City.
    public static func maneuverLine(type: String, modifier: String?, roundaboutExit: Int?, signal: Bool, inNYC: Bool) -> String? {
        let side = modifier ?? ""
        switch type {
        case "roundabout", "rotary":
            guard let n = roundaboutExit, n > 0 else { return "Roundabout. Yield to traffic inside." }
            let ord = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth"]
            return n <= ord.count ? "Roundabout. Yield, take the \(ord[n - 1]) exit." : "Roundabout. Yield, then exit \(n)."
        case "merge":
            return "Merging. Match traffic speed. Signal."
        case "off_ramp":
            return side.contains("left") ? "Exit left. Signal now." : side.contains("right") ? "Exit right. Signal now." : "Exit ahead. Signal now."
        case "turn":
            if side == "right" || side == "sharp_right" {
                guard signal else { return nil }
                return inNYC ? "New York City: no right on red." : "If red, stop. Look for No Turn sign."
            }
            if side == "left" || side == "sharp_left" { return "Left turn. Yield to oncoming cars." }
            return nil
        default:
            return nil
        }
    }

    /// The "Look for" card at a turn, for a coached driver to read at a glance: what to look for and check, a little more
    /// than the spoken line. It never says that it is safe or clear to go; the driver decides. Nil: nothing to add.
    public static func lookFor(type: String, modifier: String?, signal: Bool, stop: Bool, giveWay: Bool, inNYC: Bool) -> String? {
        let side = modifier ?? ""
        let right = side == "right" || side == "sharp_right"
        let left = side == "left" || side == "sharp_left"
        let first = stop ? "Stop fully at the line. " : giveWay ? "Slow down and yield. " : ""
        switch type {
        case "roundabout", "rotary": return "Yield to cars already in the circle. Look for people crossing."
        case "merge": return "Signal. Match the traffic speed and check over your shoulder."
        case "off_ramp", "fork": return "Signal early and check the lane beside you."
        case "u_turn": return "Look for a No U-Turn sign. Yield to all traffic."
        case "turn", "continue":
            if right {
                if signal && inNYC { return "No right on red in New York City. On green, check for people crossing." }
                if signal { return "If the light is red, stop. Look for a No Turn on Red sign. Check for people crossing, then cars from the left." }
                return first + "Check for people crossing, then cars from the left."
            }
            if left {
                if signal { return "Check the light. Yield to cars coming toward you and people crossing." }
                return first + "Yield to cross traffic, oncoming cars and people crossing."
            }
            if signal && first.isEmpty { return "Check the light. Look for people crossing." }  // a bear at a signal
            return first.isEmpty ? nil : first + "Look both ways for traffic and people."
        default:
            return first.isEmpty ? nil : first + "Look both ways for traffic and people."
        }
    }

    /// The line for a warning (script situations 4, 5, 6, 11, 13, 14), or nil when it needs no coaching.
    public static func warningLine(_ w: RoadWarning) -> String? {
        switch w.kind {
        case .stop: return w.detail == "all" ? "All-way stop. Stop fully. Check traffic and people." : "Stop sign ahead. Stop fully."
        case .giveWay: return "Yield ahead. Slow down."
        case .signals: return "Light ahead."
        case .railCrossing: return "Railroad crossing. Look both ways."
        case .schoolZone: return "School zone. Slow down."
        case .calming: return "Speed bump ahead. Slow down."
        default: return nil
        }
    }

    /// A coarse outline of the five boroughs, running down the middle of the Hudson and the Arthur Kill. Right on red is
    /// banned in New York City (NY VTL 1111) but not in its suburbs or in New Jersey. A turn within a few hundred meters of the
    /// border can be misjudged. This is a stand-in: a person should replace it with the real city boundary before release.
    static let nycOutline: [(lon: Double, lat: Double)] = rawOutline.map { v in  // pushed about 1 km outward: near the edge a driver hears the stricter rule
        let dx = v.lon - centre.lon, dy = v.lat - centre.lat, n = (dx * dx + dy * dy).squareRoot()
        return (v.lon + dx / n * 0.012, v.lat + dy / n * 0.012)
    }
    static let centre = (lon: -73.97, lat: 40.73)
    static let rawOutline: [(lon: Double, lat: Double)] = [
        (-74.255, 40.495), (-74.12, 40.50), (-74.04, 40.56), (-73.99, 40.565), (-73.93, 40.575), (-73.85, 40.575), (-73.76, 40.585),
        (-73.70, 40.59), (-73.69, 40.72), (-73.72, 40.76), (-73.73, 40.79), (-73.76, 40.83), (-73.77, 40.89), (-73.82, 40.915),
        (-73.90, 40.915), (-73.93, 40.905), (-73.945, 40.87), (-73.965, 40.83), (-73.985, 40.78), (-74.005, 40.735), (-74.03, 40.70),
        (-74.07, 40.685), (-74.09, 40.65), (-74.15, 40.645), (-74.20, 40.645), (-74.215, 40.58),
    ]

    public static func inNewYorkCity(latitude y: Double, longitude x: Double) -> Bool {
        var inside = false, j = nycOutline.count - 1
        for i in nycOutline.indices {
            let a = nycOutline[i], b = nycOutline[j]
            if (a.lat > y) != (b.lat > y), x < (b.lon - a.lon) * (y - a.lat) / (b.lat - a.lat) + a.lon { inside.toggle() }
            j = i
        }
        return inside
    }
}

/// ND-2: what to coach, and when. One cue per maneuver, one per place for a warning, and never over, before or just after a turn
/// instruction: a cue is spoken only after the maneuver's first turn prompt, in a gap that leaves `clearBefore_s` before the next one
/// and `clearAfter_s` after the last. A cue that finds no such gap is dropped, never spoken late.
public struct NewDriverCoach {
    public var level = DriverLevel.proficient
    public var muted = false          // consumed and logged, not audible
    public var alertsOnly = false     // turn prompts are not spoken, so cues about turns are not either
    private var said = Set<String>()  // maneuvers ("m:route:step") and warning places already coached
    private var signalSaid = false    // "Light ahead." once per trip
    private var route = -1            // the route the two below are measured on
    private var lastCue_m: Double?    // where the car was when the last cue was said
    private var lineAt: [String: Double] = [:]  // the place (along the route) each warning line was last said for
    private var hush = 0              // fixes still to pass in silence after something else was said (one fix a second)
    public static let breathFixes = 2
    public static let apart_s = 6.0          // from one cue to the next, so two never run together
    public static let bumpSeries_m = 200.0   // humps closer than this to each other are one series, said once
    public static let clearBefore_s = 11.0  // a prompt due within this is not talked into: room for the cue itself
    public static let sameJunction_m = 40.0
    /// "Signal now" at an exit is right only close to it: held until the exit is this near, not said after the 2 mile prompt.
    /// The line is short, so it needs less room before the exit's last prompt than `clearBefore_s`.
    public static let exitWithin_s = 22.0, exitClearBefore_s = 4.0

    public init() {}

    /// The upcoming maneuver, as the app has it.
    public struct Step {
        public var route: Int, step: Int, type: String, modifier: String?, roundaboutExit: Int?
        public var at_m: Double          // along the route, from its start
        public var inNYC: Bool
        public init(route: Int, step: Int, type: String, modifier: String?, roundaboutExit: Int?, at_m: Double, inNYC: Bool) {
            self.route = route; self.step = step; self.type = type; self.modifier = modifier; self.roundaboutExit = roundaboutExit; self.at_m = at_m; self.inNYC = inNYC
        }
    }

    /// Once per fix. `warnings`: every warning on the route. `traveled_m`, `toStep_m`, `legSpeed`: as `RoadWarningAnnouncer.update`.
    /// `busy`: something is being spoken, or a turn prompt was due on this fix or just before.
    public mutating func update(_ s: Step, warnings: [RoadWarning], traveled_m t: Double, toStep_m d: Double, legSpeed: Double, speed_mps: Double,
                                busy: Bool) -> SpokenPrompt? {
        guard level.coaches else { return nil }
        let v = max(speed_mps, 3)
        // `busy` ends when the other voice does: a cue on the very next fix would run into its last word.
        let breathing = !busy && hush > 0
        hush = busy ? Self.breathFixes : max(hush - 1, 0)
        let ts = VoicePrompt.thresholds(legSpeed: legSpeed)
        let key = "m:\(s.route):\(s.step)"
        let junction = warnings.filter { abs($0.at_m - s.at_m) < Self.sameJunction_m }
        let circle = s.type == "roundabout" || s.type == "rotary"  // its own line says to yield, and which exit
        let signedHere = junction.contains { $0.kind == .stop || ($0.kind == .giveWay && !circle) }  // a stop or yield sign takes the junction's one cue

        if s.route != route { route = s.route; lastCue_m = nil; lineAt = [:] }  // a reroute measures from its own start
        // What could be said now.
        var options: [(ahead: Double, key: String, line: String, at_m: Double?)] = []
        let exit = s.type == "off_ramp"
        if !said.contains(key), !signedHere, !alertsOnly, d < (ts.first ?? 0), !exit || d / v <= Self.exitWithin_s,
           let line = Coaching.maneuverLine(type: s.type, modifier: s.modifier, roundaboutExit: s.roundaboutExit,
                                            signal: junction.contains { $0.kind == .signals }, inNYC: s.inNYC) {
            options.append((d, key, line, nil))
        }
        for w in warnings where !said.contains(w.placeKey) && w.at_m <= s.at_m + Self.sameJunction_m {  // not past the maneuver: the road turns there
            let ahead = w.at_m - t
            guard ahead > 0, ahead <= RoadWarnings.lookahead_m(speed_mps: v, kind: w.kind), let line = Coaching.warningLine(w) else { continue }
            // Rail crossings and school zones have their own spoken alert, which speaks the coaching words at a coached level.
            if w.kind == .railCrossing || w.kind == .schoolZone { continue }
            if w.kind == .giveWay && circle && junction.contains(where: { $0.id == w.id }) { continue }  // the circle's own yield sign
            // A signal: beginners, once per trip, and not the one the turn's own line already covers.
            if w.kind == .signals && (level != .beginner || signalSaid || junction.contains(where: { $0.id == w.id })) { continue }
            if let prev = lineAt[line] {
                if w.kind == .calming, w.at_m - prev < Self.bumpSeries_m { said.insert(w.placeKey); lineAt[line] = max(prev, w.at_m); continue }
                if prev > t { continue }  // the same words again only once the car is past the place they were said for
            }
            options.append((ahead, w.placeKey, line, w.at_m))
        }
        // Too late to be useful: dropped, not spoken late.
        for o in options where o.ahead / v < RoadWarningAnnouncer.latest_s { said.insert(o.key) }
        func quiet(_ clear: Double) -> Bool { RoadWarningAnnouncer.turnQuiet(toStep_m: d, legSpeed: legSpeed, speed_mps: v, clearBefore: clear) }
        guard !busy, !breathing, lastCue_m.map({ t - $0 >= v * Self.apart_s }) ?? true,
              let pick = options.filter({ !said.contains($0.key) && quiet(exit && $0.key == key ? Self.exitClearBefore_s : Self.clearBefore_s) })
                .min(by: { $0.ahead < $1.ahead }) else { return nil }
        said.insert(pick.key)
        lastCue_m = t
        if let at = pick.at_m { lineAt[pick.line] = at }
        if pick.line == "Light ahead." { signalSaid = true }
        if signedHere { said.insert(key) }
        return SpokenPrompt(text: pick.line, audible: !muted)
    }

    /// Navigation ended: forget what was said.
    public mutating func reset() { said = []; signalSaid = false; route = -1; lastCue_m = nil; lineAt = [:]; hush = 0 }
}
