import Foundation
import LowbridgeEngine

/// What to say and when (LB-028). Pure functions of plain values; no AVFoundation, so `swift test` covers them.
public enum VoicePrompt {
    /// The points before a maneuver at which it is spoken, farthest first. `now` is the last one, said without a distance.
    public enum Stage: Int, Comparable {
        case twoMiles, oneMile, ahead, now
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// Where the prompts for a maneuver fall, farthest first. The kind of road comes from the planned speed of the leg that leads
    /// there (m/s); the last prompt comes from the speed the car is doing now, so it is heard the same number of seconds ahead
    /// however fast that is (freeway 12 s, main road 9 s, city street 7 s, more for a long sentence: `talk_s`). Without a
    /// speed the leg's is used. Name-only "continue"s are not spoken; a merge and an arrival are said once, when there.
    /// `known`: a junction the driver takes all the time (`KnownRoads`): one prompt at the turn, and on a freeway one half a mile before it.
    public static func stages(type: String = "turn", legSpeed: Double, speed: Double? = nil, talk_s: Double = 0, lanes: Bool = false,
                              known: Bool = false) -> [(stage: Stage, distance_m: Double)] {
        let v = speed.flatMap { $0 >= 0 ? $0 : nil } ?? legSpeed
        let road = max(legSpeed, v - 4)  // well over the planned speed: treated as the faster kind of road
        let extra = max(0, talk_s - 3)
        func last(_ lead: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v * (lead + extra), lo), hi).rounded() }
        let near = road >= 20 ? last(12, 200, 480) : road >= 11 ? last(9, 130, 230) : last(7, 60, 110)
        switch type {
        case "continue": return []
        case "arrive", "arrive_waypoint": return [(.now, min(max(v * 3, 35), 50).rounded())]  // "You have arrived" is said at the place, not before it
        case "merge": return [(.now, near)]
        default:
            if known { return (road >= 20 ? [(stage: .ahead, distance_m: detailWithin_m)] : []) + [(stage: .now, distance_m: near)] }
            let halfMile: [(Stage, Double)] = lanes ? [(.ahead, detailWithin_m)] : []  // lanes are said within half a mile: in time to take them
            let far: [(Stage, Double)] = road >= 20 ? [(.twoMiles, 3219), (.oneMile, 1609)] + halfMile : road >= 11 ? [(.ahead, 805)] : [(.ahead, 250)]
            return far.map { (stage: $0.0, distance_m: $0.1) } + [(stage: .now, distance_m: near)]
        }
    }

    /// The prompt distances of a turn, farthest first: what the road warnings and coaching cues keep clear of.
    public static func thresholds(legSpeed v: Double, speed: Double? = nil) -> [Double] {
        stages(legSpeed: v, speed: speed).map(\.distance_m)
    }

    /// The stage to speak now for a maneuver `d` meters ahead. `spoken` holds the ones already used; the rest that are due are
    /// marked used too, but only the nearest is spoken (after a short leg, say, the 2 mi prompt is skipped), and not even that
    /// when the next one is within 25%. Nothing farther out than a stage already used is ever said.
    public static func due(stages: [(stage: Stage, distance_m: Double)], spoken: inout Set<Stage>, d: Double, talking_m: Double = 0) -> Stage? {
        let used = spoken.max()
        let due = stages.filter { s in d <= s.distance_m && (used.map { s.stage > $0 } ?? true) }
        spoken.formUnion(due.map(\.stage))
        // Not when the next one is about to be due, or would fall while this one is still being said (`talking_m`: how far the car gets meanwhile).
        if let next = stages.first(where: { $0.distance_m < d }), d < max(next.distance_m * 1.25, next.distance_m + talking_m), !spoken.contains(next.stage) { return nil }
        return due.last?.stage
    }

    /// "In half a mile, take exit 4A toward Chapel Hill Street"; at the turn (the last threshold) just the instruction.
    public static func text(instruction: String, type: String, threshold t: Double, last: Bool, d: Double, metric: Bool = false) -> String {
        let arrival = type == "arrive" || type == "arrive_waypoint"
        let body = speakable(arrival ? arrivalLine(instruction) : instruction)
        if last || arrival { return body }  // "You have arrived at stop 1, Name" (LB-051)
        let dist = d >= t * 0.8 ? t : d
        return "In \(metric ? MetricSpeech.distance(dist) : distance(dist)), " + body.prefix(1).lowercased() + body.dropFirst()
    }

    /// The engine's arrival instruction is written for the approach ("Destination ahead", "Stop 1 ahead: Name"); once there it reads
    /// "You have arrived", "You have arrived at stop 1, Name". Anything after it (the side of the street) is kept.
    public static func arrivalLine(_ instruction: String) -> String {
        instruction.replacingOccurrences(of: "^Destination ahead", with: "You have arrived", options: .regularExpression)
            .replacingOccurrences(of: #"^Stop (\d+) ahead: "#, with: "You have arrived at stop $1, ", options: .regularExpression)
            .replacingOccurrences(of: #"^Stop (\d+) ahead"#, with: "You have arrived at stop $1", options: .regularExpression)
    }

    /// Spoken distance: "2 miles", "half a mile", "a quarter mile", "800 feet".
    public static func distance(_ m: Double) -> String {
        let mi = m / 1609.344
        if mi >= 0.9 {
            let n = (mi * 2).rounded() / 2
            return n == 1 ? "1 mile" : n.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(n)) miles" : "\(n) miles"
        }
        if mi >= 0.375 { return "half a mile" }  // 0.4 mi is nearer a half than a quarter
        if mi >= 0.2 { return "a quarter mile" }
        let ft = m * 3.28084
        return "\(Int((ft / (ft > 500 ? 100 : 50)).rounded()) * (ft > 500 ? 100 : 50)) feet"
    }

    /// US state route prefixes (North Carolina is left out on purpose: "N C 147" is how it has always been read, LB-028) as the signs and drivers say them: "CA-110" is "California 110", "SR-520" "State Route 520".
    static let routePrefixes: [String: String] = [
        "SR": "State Route", "CR": "County Road", "FM": "F M", "RM": "R M", "US": "U S", "PR": "P R", "SH": "State Highway",
        "AL": "Alabama", "AK": "Alaska", "AZ": "Arizona", "AR": "Arkansas", "CA": "California", "CO": "Colorado", "CT": "Connecticut", "DE": "Delaware",
        "FL": "Florida", "GA": "Georgia", "HI": "Hawaii", "ID": "Idaho", "IL": "Illinois", "IN": "Indiana", "IA": "Iowa", "KS": "Kansas",
        "KY": "Kentucky", "LA": "Louisiana", "ME": "Maine", "MD": "Maryland", "MA": "Massachusetts", "MI": "Michigan", "MN": "Minnesota",
        "MS": "Mississippi", "MO": "Missouri", "MT": "Montana", "NE": "Nebraska", "NV": "Nevada", "NH": "New Hampshire", "NJ": "New Jersey",
        "NM": "New Mexico", "NY": "New York", "ND": "North Dakota", "OH": "Ohio", "OK": "Oklahoma", "OR": "Oregon",
        "PA": "Pennsylvania", "RI": "Rhode Island", "SC": "South Carolina", "SD": "South Dakota", "TN": "Tennessee", "TX": "Texas", "UT": "Utah",
        "VT": "Vermont", "VA": "Virginia", "WA": "Washington", "WV": "West Virginia", "WI": "Wisconsin", "WY": "Wyoming",
    ]

    /// Road refs and directions the way a person reads them: "I-40 E" is "I 40 east", "NC-147" is "North Carolina 147", "US-15" is "U S 15",
    /// "SR-520" is "State Route 520". Also what the engine writes for an exit: "22A-E" is read "22 A through E".
    public static func speakable(_ s: String) -> String {
        var out = s
        let dirs = ["N": "north", "S": "south", "E": "east", "W": "west"]
        let re = try! NSRegularExpression(pattern: #"\b([A-Z]{1,3})-(\d+[A-Z]?)(?: ([NSEW])\b)?"#)
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            let g = (1...3).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
            let letters = routePrefixes[g[0]!] ?? (g[0]!.count == 1 ? g[0]! : g[0]!.map(String.init).joined(separator: " "))
            let say = letters + " " + g[1]! + (g[2].map { " " + dirs[$0]! } ?? "")
            out.replaceSubrange(Range(m.range, in: out)!, with: say)
        }
        // "Mass Pike W", "US-90 Business E": a letter at the end of such a name is its direction. Not "County Highway E", which is a name
        while let r = out.range(of: #"(?<=\b(Business|Pike|Parkway|Expressway|Turnpike|Freeway) )[NSEW](?=$|[,.]| (and|toward|for|then)\b)"#, options: .regularExpression) { out.replaceSubrange(r, with: dirs[String(out[r])]!) }
        if let r = out.range(of: #"(?<=[Ee]xit )(\d+)([A-Z])-([A-Z])\b"#, options: .regularExpression) {
            let parts = out[r].split(separator: "-"), n = parts[0]
            out.replaceSubrange(r, with: "\(n.dropLast()) \(n.last!) through \(parts[1])")
        }
        return out
    }

    /// Two maneuvers close together are said as one: "turn right onto Main Street, then turn left onto 2nd Avenue" (US-25). `gap_m` is the
    /// distance between them (`distance_m` of the first). Close is what the car covers in about 10 s at the leg's speed, between 120 and 300 m.
    /// Not before the arrival (it says itself), not for a "continue" or a merge that follows, and not after a maneuver that has no road to name.
    /// After a long first sentence the second is cut to its verb: "…, then turn left".
    public static func chained(_ first: Maneuver, next: Maneuver?, legSpeed: Double) -> String {
        let head = brief(first.instruction)
        return head + (then(first, next: next, legSpeed: legSpeed, after: head) ?? "")
    }

    private static func then(_ first: Maneuver, next: Maneuver?, legSpeed: Double, after head: String) -> String? {
        guard let n = next, !["arrive", "arrive_waypoint", "depart", "continue", "merge"].contains(n.type),
              !["arrive", "arrive_waypoint", "continue"].contains(first.type) else { return nil }
        // Close in time on the stretch between the two, not on the way to the first: a merge is reached on a slow ramp and left at speed.
        let between = first.duration_s > 0 ? first.distance_m / first.duration_s : 0
        guard first.distance_m <= min(max(max(legSpeed, between) * 10, 120), between >= 20 ? 450 : 300) else { return nil }
        var t = ["fork", "keep", "off_ramp"].contains(n.type) ? withLanes(n) : brief(n.instruction)
        if t.hasPrefix("At the end of the road, ") { t = String(t.dropFirst("At the end of the road, ".count)) }  // "then" says it is next
        if n.type == "roundabout" { t = t.replacingOccurrences(of: "At the roundabout", with: "At the next roundabout") }
        if head.split(separator: " ").count > 8, let cut = [" onto ", " for ", " toward "].compactMap({ t.range(of: $0)?.lowerBound }).min() {
            t = String(t[..<cut])
        }
        return ", then " + lowered(t)
    }

    static func lowered(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }

    /// "the I-85 / US-15 ramp" is the I-85 ramp.
    static func oneRamp(_ s: String) -> String { s.replacingOccurrences(of: #"( the [^/,]+?)(?: / [^/,]+?)+ ramp\b"#, with: "$1 ramp", options: .regularExpression) }

    /// "1 and a half miles", not "one point five miles".
    static func halfMiles(_ s: String) -> String { s.replacingOccurrences(of: #"\b(\d+)\.5 miles\b"#, with: "$1 and a half miles", options: .regularExpression) }

    /// For a new driver, who can hold one thing at a time: what follows ", then" is the way alone, without its lanes and signs, and once the
    /// sign of an exit, ramp or split has been said (`again`) it is not read out again, unless it is all there is to tell the exit by:
    /// "In 1 mile, take exit 67". The street behind ", then" is named when its own turn comes up.
    static func plain(_ text: String, again: Bool) -> String {
        guard ["In ", "Head ", "Continue "].contains(where: text.hasPrefix) else { return text }
        func cut(_ s: String, _ marks: [String]) -> String { marks.compactMap { s.range(of: $0)?.lowerBound }.min().map { String(s[..<$0]) } ?? s }
        let parts = halfMiles(text).components(separatedBy: ", then ")
        var head = parts[0]
        if again, text.hasPrefix("In ") { head = cut(cut(head, [" toward "]), head.range(of: #"\bexit \d"#, options: .regularExpression) != nil ? [" for "] : []) }
        guard parts.count > 1 else { return head }
        let way = cut(parts[1].replacingOccurrences(of: #"\buse the [^,]*? lanes?( from the (left|right))? to "#, with: "", options: .regularExpression), [" for ", " toward ", " onto ", " to stay on "])
        return head + ", then " + way
    }

    /// A sign can list four names; a driver can take in two, and "slash" is not a word on the road: "toward Santa Monica and
    /// Sacramento", "onto I-395 S". For speech only; the card keeps the whole list.
    public static func brief(_ instruction: String) -> String {
        let line = oneRamp(instruction)
        let markers = [" onto ", " stay on ", " for ", " toward "]
        let cuts = markers.compactMap { line.range(of: $0) }.sorted { $0.lowerBound < $1.lowerBound }
        guard let first = cuts.first else { return line }
        var out = String(line[..<first.lowerBound])
        for (i, m) in cuts.enumerated() {
            let end = i + 1 < cuts.count ? max(cuts[i + 1].lowerBound, m.upperBound) : line.endIndex
            let parts = line[m.upperBound..<end].components(separatedBy: " / ")
            out += line[m] + (line[m] == " onto " || line[m] == " stay on " ? parts[0] : parts.prefix(2).joined(separator: " and "))
        }
        return out
    }

    /// The lanes to use, from the map's turn:lanes only: "the right 2 lanes". Nil when every lane will do or the map marks none.
    public static func lanes(_ g: LaneGuidance?) -> String? {
        guard let g else { return nil }
        let n = g.lanes.count, t = g.lanes.indices.filter { g.lanes[$0].preferred }
        guard n > 1, let lo = t.first, let hi = t.last, t.count < n, hi - lo == t.count - 1 else { return nil }
        let c = t.count, right = n - 1 - hi
        if lo == 0 { return c == 1 ? "the left lane" : "the left \(c) lanes" }
        if right == 0 { return c == 1 ? "the right lane" : "the right \(c) lanes" }
        if lo == right { return c == 1 ? "the middle lane" : "the middle \(c) lanes" }
        let ordinals = ["", "", "second", "third", "fourth", "fifth", "sixth"]
        let (k, side) = right < lo ? (right + 1, "right") : (lo + 1, "left")
        return c == 1 && k < ordinals.count ? "the \(ordinals[k]) lane from the \(side)" : nil
    }

    /// The first maneuver at or after `step` that is spoken about: "continue onto" (a new name, the same way ahead) is not.
    public static func spokenStep(_ ms: [Maneuver], from step: Int) -> Int {
        var k = step
        while k + 1 < ms.count && ms[k].type == "continue" { k += 1 }
        return k
    }

    static let laneTypes: Set<String> = ["off_ramp", "on_ramp", "fork", "keep", "turn", "u_turn"]
    static func hasLanes(_ m: Maneuver) -> Bool { laneTypes.contains(m.type) && lanes(m.lane_guidance) != nil }

    /// The maneuver with its lanes: "Use the right 2 lanes to take exit 4A toward Raleigh". For exits, ramps, splits and turns.
    static func withLanes(_ m: Maneuver) -> String {
        let body = brief(m.instruction)
        guard laneTypes.contains(m.type), let l = lanes(m.lane_guidance) else { return body }
        let tee = "At the end of the road, "
        if body.hasPrefix(tee) { return tee + "use \(l) to " + body.dropFirst(tee.count) }
        // "Keep right to stay on 9th Avenue" and "Keep right at the fork to take exit 5": the lane says which side already.
        let action = body.range(of: #"^(Keep|Bear) (left|right)( at the fork)? to (?=take |stay on )"#, options: .regularExpression).map { String(body[$0.upperBound...]) } ?? body
        return "Use \(l) to " + lowered(action)
    }

    /// Only the direction: "Turn left", "Keep right at the fork". For a turn so close that the full sentence would end after it.
    public static func directionOnly(_ instruction: String) -> String {
        var t = instruction
        if t.hasPrefix("At the end of the road, ") { t = String(t.dropFirst("At the end of the road, ".count)) }
        if let cut = [" onto ", " to stay on ", " on ", " to take ", " for ", " toward "].compactMap({ t.range(of: $0)?.lowerBound }).min() { t = String(t[..<cut]) }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    /// Nearer than this (about 500 feet) the last prompt is the bare instruction: "Turn left" means this turn.
    public static let bareWithin_m = 150.0

    /// Lanes and "then …" are said only this close to the maneuver (the lane window of `LaneMoments`): farther out the road may
    /// not have these lanes yet, and the second turn is too early to matter.
    public static let detailWithin_m = 805.0

    /// The lane words of `m` name a side in `avoid`, where a lane still leaves or ends before the turn (`LaneCues.trapSides`).
    static func clashes(_ m: Maneuver, avoid: Set<String>) -> Bool {
        lanes(m.lane_guidance).map { l in avoid.contains { l.contains($0) } } ?? false
    }

    /// What is said for maneuver `m` when it is `d` meters ahead. "The left lanes" and "the right lanes" hold as the road widens;
    /// a middle lane, or one counted from a side, only where the map has the lanes, so it is left out farther back.
    public static func sentence(_ m: Maneuver, next: Maneuver?, legSpeed: Double, d: Double, avoid: Set<String> = []) -> String {
        guard d <= detailWithin_m else { return brief(m.instruction) }
        let sided = lanes(m.lane_guidance).map { $0.hasPrefix("the left") || $0.hasPrefix("the right") } ?? true
        let near = sided || d <= max(m.lane_guidance?.starts_at_m ?? 0, 60)
        let head = near && !clashes(m, avoid: avoid) ? withLanes(m) : brief(m.instruction)
        return head + (then(m, next: next, legSpeed: legSpeed, after: head) ?? "")
    }

    /// What is said at a junction the driver knows: the action alone, "Turn left", "Take exit 4A". The turn that follows at once is
    /// named the same way when it is known too. Nil when it is not: the whole sentence is said, so the new turn is not cut short.
    public static func knownSentence(_ m: Maneuver, next: Maneuver?, nextKnown: Bool, legSpeed: Double) -> String? {
        func action(_ s: String) -> String {
            var t = s.hasPrefix("At the end of the road, ") ? String(s.dropFirst("At the end of the road, ".count)) : s
            // not " on ": "Take the ramp on the left" keeps its side
            if let cut = [" onto ", " to stay on ", " to take ", " for ", " toward "].compactMap({ t.range(of: $0)?.lowerBound }).min() { t = String(t[..<cut]) }
            return t.prefix(1).uppercased() + t.dropFirst()
        }
        guard chained(m, next: next, legSpeed: legSpeed).contains(", then ") else { return action(m.instruction) }
        guard nextKnown, let n = next else { return nil }
        return action(m.instruction) + ", then " + lowered(action(n.instruction))
    }

    /// The road to name on a long leg: its first ref ("US-89": what the signs along a rural highway say) over a local street name that only holds in town.
    public static func legRoad(_ m: Maneuver) -> String {
        guard let r = m.ref.split(separator: ";").first.map({ String($0).trimmingCharacters(in: .whitespaces) }), !r.isEmpty else { return m.road }
        return r.replacingOccurrences(of: #"^([A-Z]{1,3}) (?=\d)"#, with: "$1-", options: .regularExpression)
    }

    /// From here on the road to stay on is named first: "Continue on I-90 for 25 miles, then take exit 279".
    public static let farAhead_m = 3219.0

    /// How far off the next maneuver is, finer than `distance` between half a mile and a mile so that a preview does not read the
    /// same as the prompt that follows it.
    public static func previewDistance(_ m: Double, metric: Bool = false) -> String {
        if metric { return MetricSpeech.distance(m) }
        let mi = m / 1609.344
        if mi >= 10 { return "\(Int(mi.rounded())) miles" }
        if mi >= 0.625 && mi < 0.9 { return "three quarters of a mile" }
        return distance(m)
    }

    /// What comes next, said from well before it: "In half a mile, turn left onto Oak Street", "Continue on I 40 west for 25 miles, then
    /// take exit 279", "Your destination is 2 miles ahead".
    public static func preview(_ ms: [Maneuver], step i: Int, d: Double, metric: Bool = false) -> String {
        let m = ms[i], far = previewDistance(d, metric: metric)
        if m.type == "arrive" { return "Your destination is \(far) ahead" }
        if m.type == "arrive_waypoint" { return "Stop \(NextTurns.stopNumber(ms, i)) is \(far) ahead" }
        var action = brief(m.instruction)
        guard d >= farAhead_m, i > 0 else { return speakable("In \(far), " + lowered(action)) }
        if let cut = [" for ", " toward "].compactMap({ action.range(of: $0)?.lowerBound }).min() { action = String(action[..<cut]) }  // the sign comes with the next prompt
        let road = legRoad(ms[i - 1])
        return speakable((road.isEmpty ? "Continue" : "Continue on \(road)") + " for \(far), then " + lowered(action))
    }

    /// A tap on the header: the turn ahead and the one after it, whole, whenever the driver is not sure.
    public static func again(_ ms: [Maneuver], step: Int, toStep_m: Double, metric: Bool = false, endIsDestination: Bool = true,
                             avoid: Set<String> = []) -> String? {
        guard let next = NextTurns.of(ms, step: step, toStep_m: toStep_m, endIsDestination: endIsDestination), next.index > 0 else { return nil }
        let m = ms[next.index], d = next.toTurn_m, arrival = m.type == "arrive" || m.type == "arrive_waypoint"
        if arrival && !endIsDestination && m.type == "arrive" { return nil }
        let action = d <= detailWithin_m && !clashes(m, avoid: avoid) ? withLanes(m) : brief(m.instruction)
        var out = arrival ? preview(ms, step: next.index, d: d, metric: metric)
            : speakable(d <= bareWithin_m ? action : "In \(previewDistance(d, metric: metric)), " + lowered(action))
        guard let then = next.then else { return out }
        let t = ms[then.index], gap = previewDistance(then.gap_m, metric: metric)
        if t.type == "arrive" || t.type == "arrive_waypoint" {
            out += then.rightAway ? ". \(t.type == "arrive" ? "Your destination" : "Stop \(NextTurns.stopNumber(ms, then.index))") is right there"
                : ". \(t.type == "arrive" ? "Your destination" : "Stop \(NextTurns.stopNumber(ms, then.index))") is \(gap) after that"
        } else if then.rightAway {
            out += ", then " + lowered(speakable(brief(t.instruction)))
        } else {
            out += ". Then, after \(gap), " + lowered(speakable(brief(t.instruction)))
        }
        return out
    }
}

/// One prompt to speak. `audible` is false while muted: the prompt is still consumed and logged, just not spoken.
public struct SpokenPrompt: Equatable {
    public let text: String
    public let audible: Bool
}

/// The once-only and mute state around `VoicePrompt`. The app-side `VoiceGuide` only speaks what this returns.
public struct VoicePrompter {
    public var muted = false
    public var alertsOnly = false   // NAV-14: turn prompts are consumed and logged, not spoken
    public var metric = false       // NAV-14: "In 800 meters"
    private var halted = false                  // off-route detected: silent until the reroute's `reset(for:)`
    private var route = -1                      // the route `spoken` belongs to
    private var spoken: [Int: Set<VoicePrompt.Stage>] = [:]  // stages used, by maneuver (the snap can step back across a corner)
    private var said: [String: (route: Int, at: GeoPoint)] = [:]  // each sentence used up, by text: the route and where it was said (LB-077)
    private var toldAt_m: [Int: Double] = [:]   // how far ahead each maneuver was when it was last told
    /// Told within this long, a maneuver is told again only close to it: a fork just after an exit otherwise gets two long sentences in a row.
    static let again_s = 10.0
    /// A reroute that says a sentence again within this distance of where it was said is a stationary reroute loop
    /// (a parked phone drifts tens of meters, and each reroute starts from a different drifted fix).
    public static let repeatRadius_m = 150.0
    /// The time of the "In 350 feet, " a farther prompt starts with, and a breath before the next one. Not counted for a lane prompt: lanes are worth hearing early.
    static let leadIn_s = 2.5

    public init() {}

    /// Once per fix. A new route (a reroute) starts with nothing spoken. Returns the prompt due now, if any.
    /// `speed_mps`: how fast the car is going (nil: the leg's planned speed). `talk_s`: how long the last prompt takes to say.
    /// `known`: see `VoicePrompt.stages`. `place`: what tells this turn from others that are said in the same words ("Turn left").
    public mutating func update(route: Int, step: Int, type: String, instruction: String, legSpeed: Double, speed_mps: Double? = nil,
                                talk_s: Double = 0, lanes: Bool = false, toStep_m d: Double, at: GeoPoint? = nil,
                                known: Bool = false, place: String = "") -> SpokenPrompt? {
        if self.route != route { reset(for: route) }
        if halted { return nil }
        let v = max(speed_mps ?? legSpeed, 3)
        if let told = toldAt_m[step], told - d < v * Self.again_s, d > min(max(v * 7, 60), VoicePrompt.bareWithin_m) { return nil }
        let stages = VoicePrompt.stages(type: type, legSpeed: legSpeed, speed: speed_mps, talk_s: talk_s, lanes: lanes, known: known)
        guard let stage = VoicePrompt.due(stages: stages, spoken: &spoken[step, default: []], d: d, talking_m: (speed_mps ?? legSpeed) * (talk_s + (lanes ? 0 : Self.leadIn_s))),
              let t = stages.first(where: { $0.stage == stage })?.distance_m else { return nil }
        // An early prompt that would read the same distance as the next one ("In half a mile" twice) is left to that one.
        if stage != .now, let next = stages.first(where: { $0.stage > stage }),
           VoicePrompt.distance(d >= t * 0.8 ? t : d) == VoicePrompt.distance(next.distance_m) { return nil }
        // The last prompt says "In a quarter mile, …" when it is farther out than `bareWithin_m`: another exit or side street can sit in between.
        let text = VoicePrompt.text(instruction: instruction, type: type, threshold: t, last: stage == .now && d <= VoicePrompt.bareWithin_m, d: d, metric: metric)
        // LB-077: parked with GPS drift, the car goes off the route, reroutes and is told the same thing again, over and over
        // (each new route starts with nothing spoken). The same sentence on a new route, with the car still where it was said, is not new.
        if let at {
            let key = text + place
            if let l = said[key], l.route != route, RouteTracker.meters(l.at, at) < Self.repeatRadius_m { return nil }
            said[key] = (route, at)
        }
        toldAt_m[step] = d
        return SpokenPrompt(text: text, audible: !muted && (!alertsOnly || type == "arrive" || type == "arrive_waypoint"))
    }

    private var previewed: Set<Int> = []
    static let previewGap_s = 8.0

    /// Once per fix: when a turn is behind the car and the next maneuver's first prompt is still a way off, says what it is and how
    /// far, so the driver never goes on without knowing what comes next. Once per maneuver, and not for one already told.
    public mutating func preview(route: Int, maneuvers ms: [Maneuver], upcoming: Int, toStep_m: Double, speed_mps: Double? = nil, at: GeoPoint? = nil,
                                 endIsDestination: Bool = true) -> SpokenPrompt? {
        if self.route != route { reset(for: route) }
        guard !halted, upcoming > 0, upcoming < ms.count else { return nil }
        let step = VoicePrompt.spokenStep(ms, from: upcoming), m = ms[step], prev = ms[step - 1]
        guard toldAt_m[step] == nil, !previewed.contains(step) else { return nil }
        let d = toStep_m + ms[upcoming..<step].reduce(0) { $0 + $1.distance_m }
        var k = upcoming - 1, driven = ms[k].distance_m - toStep_m  // since the last maneuver that was more than a new name
        while k > 0 && ms[k].type == "continue" { k -= 1; driven += ms[k].distance_m }
        let legSpeed = prev.duration_s > 0 ? prev.distance_m / prev.duration_s : 0
        let v = max(speed_mps ?? legSpeed, 3)
        // Out of the junction first; at the start of a drive, after the way to start has been said.
        let settle = ms[k].type == "depart" ? max(Self.departWithin_m, v * 6) : max(ms[k].type == "roundabout" ? 80 : 30, v * 3)
        guard driven >= settle else { return nil }
        if m.type == "arrive" || m.type == "arrive_waypoint" {
            guard m.type == "arrive_waypoint" || endIsDestination, d >= ArrivalAheadCue.farthest_m * 1.25 else { return nil }  // nearer, the arrival lines do it
        }
        let text = VoicePrompt.preview(ms, step: step, d: d, metric: metric)
        let next = VoicePrompt.stages(type: m.type, legSpeed: legSpeed, speed: speed_mps, lanes: VoicePrompt.hasLanes(m)).first { $0.distance_m < d }
        // Not when the first prompt is about to say the same: too close behind it, or the same distance in the same words.
        guard (d - (next?.distance_m ?? 0)) / v >= max(Self.previewGap_s, Double(text.split(separator: " ").count) / 2.7 + 3) else { return nil }
        if let next, VoicePrompt.previewDistance(d, metric: metric) == VoicePrompt.previewDistance(next.distance_m, metric: metric) { return nil }
        if let at {
            if let l = said[text], l.route != route, RouteTracker.meters(l.at, at) < Self.repeatRadius_m { return nil }  // LB-077
            said[text] = (route, at)
        }
        previewed.insert(step); toldAt_m[step] = d
        return SpokenPrompt(text: text, audible: !muted && !alertsOnly)
    }

    /// Once per fix, what the turn voice says about the upcoming maneuver (the app and `guidance-dump` both call this, so
    /// the dump shows exactly what the driver hears). `maneuvers`, `step`: the route and the maneuver ahead. `speed_mps`: the
    /// car's speed. `arrivalSide`: the destination's side of the street, when known.
    public mutating func guide(route: Int, maneuvers ms: [Maneuver], step upcoming: Int, toStep_m: Double, speed_mps: Double? = nil, at: GeoPoint?,
                               features: [RoadFeature]? = nil, arrivalSide: StreetSide?, endIsDestination: Bool = true,
                               avoid: Set<String> = [], start: String? = nil, known: Set<Int> = []) -> SpokenPrompt? {
        guard upcoming > 0, upcoming < ms.count else { return nil }
        let before = ms[upcoming - 1]
        // A name change is not spoken, so what comes after it is what the driver needs to hear about, in good time.
        let step = VoicePrompt.spokenStep(ms, from: upcoming)
        let d = toStep_m + ms[upcoming..<step].reduce(0) { $0 + $1.distance_m }
        let m = ms[step], prev = ms[step - 1], next = step + 1 < ms.count ? ms[step + 1] : nil
        let legSpeed = prev.duration_s > 0 ? prev.distance_m / prev.duration_s : 0
        // A junction the driver knows: fewer prompts, and only the action.
        let short = known.contains(step) ? VoicePrompt.knownSentence(m, next: next, nextKnown: known.contains(step + 1), legSpeed: legSpeed) : nil
        var said = short ?? VoicePrompt.sentence(m, next: next, legSpeed: legSpeed, d: d, avoid: avoid)
        var full = short ?? VoicePrompt.sentence(m, next: next, legSpeed: legSpeed, d: 0)
        // "At the light, …", when the map has one at the turn
        said = JunctionCue.phrase(said, maneuvers: ms, step: step, features: features, toStep_m: d)
        full = JunctionCue.phrase(full, maneuvers: ms, step: step, features: features, toStep_m: 0)
        if m.type == "arrive" {  // NAV-24: "…Your destination is on the right"
            said = ArrivalSide.spoken(instruction: said, side: arrivalSide)
            full = said
        }
        var turn = update(route: route, step: step, type: m.type, instruction: said, legSpeed: legSpeed, speed_mps: speed_mps,
                          talk_s: Double(full.split(separator: " ").count) / 2.7, lanes: VoicePrompt.hasLanes(m), toStep_m: d, at: at,
                          known: short != nil, place: short == nil ? "" : m.instruction)
        // At the ramp itself, a short word when the last prompt was far back: "Take exit 284 now".
        let pace = max(speed_mps ?? legSpeed, 3)
        if turn == nil, short == nil, !halted, m.type == "off_ramp", spoken[step]?.contains(.now) == true, let told = toldAt_m[step],
           d > 0, d <= min(max(pace * 4, 70), 110), told - d >= max(pace * 8, 150) {  // 40 m was heard too late on a drive
            toldAt_m[step] = d
            turn = SpokenPrompt(text: VoicePrompt.speakable(m.exit_ref.isEmpty ? "Take the exit now" : "Take exit \(m.exit_ref) now"), audible: !muted && !alertsOnly)
        }
        // Just named after "then": not told again on its own a few seconds later, only where it is due.
        if turn?.text.contains(", then ") == true, m.distance_m <= Self.namedWithin_m { spoken[step + 1, default: []].formUnion([.twoMiles, .oneMile, .ahead]) }
        // A turn that comes up right after the one before (or a route that starts on top of one): if the car is there before the
        // sentence ends, only the direction. Off-ramps keep their number, roundabouts their exit.
        if let t = turn, !["arrive", "arrive_waypoint", "roundabout", "off_ramp", "on_ramp", "merge"].contains(m.type),
           d <= VoicePrompt.bareWithin_m, d < max(speed_mps ?? legSpeed, 3) * Double(t.text.split(separator: " ").count) / 2.7 {
            let chain = t.text.range(of: ", then ")
            var short = VoicePrompt.directionOnly(String(t.text[..<(chain?.lowerBound ?? t.text.endIndex)]))  // lanes stay, the road name goes
            if d < max(speed_mps ?? legSpeed, 3) * Double(short.split(separator: " ").count) / 2.7 { short = VoicePrompt.directionOnly(m.instruction) }
            if let chain { short += String(t.text[chain.lowerBound...]) }  // the turn after it is still named
            turn = SpokenPrompt(text: VoicePrompt.speakable(short), audible: t.audible)
        }
        // A turn behind the car and the next one still far off: say what it is now.
        let early = turn == nil && short == nil ? preview(route: route, maneuvers: ms, upcoming: upcoming, toStep_m: toStep_m, speed_mps: speed_mps, at: at, endIsDestination: endIsDestination) : nil
        // How long the car takes to reach the point where the next prompt cuts in: what is said at the start has to fit.
        let v = speed_mps.flatMap { $0 >= 0 ? $0 : nil } ?? legSpeed
        let ahead = VoicePrompt.stages(type: m.type, legSpeed: legSpeed, speed: speed_mps, talk_s: Double(full.split(separator: " ").count) / 2.7,
                                       lanes: VoicePrompt.hasLanes(m), known: short != nil).first { $0.distance_m < d }
        let room_s = v > 0 ? max(d - (ahead?.distance_m ?? d), 0) / v : .infinity
        let out = departing(ms[0], words: start, upcoming: upcoming, driven_m: before.distance_m - toStep_m, room_s: room_s, then: turn ?? early)  // one prompt a fix: a second would cut the first off
        return turningBack(ms, upcoming: upcoming, driven_m: before.distance_m - toStep_m, room_s: room_s, then: out)
    }

    private var turnedBack: Set<Int> = []
    /// Leaving a stop against the way it was reached: "Head back the way you came", once, ahead of the first turn after the stop.
    private mutating func turningBack(_ ms: [Maneuver], upcoming: Int, driven_m: Double, room_s: Double, then next: SpokenPrompt?) -> SpokenPrompt? {
        guard !halted, upcoming >= 2, ms[upcoming - 1].type == "depart", ms[upcoming - 2].type == "arrive_waypoint",
              driven_m < Self.departWithin_m, turnedBack.insert(upcoming - 2).inserted else { return next }
        let change = abs((ms[upcoming - 1].bearing_after_deg - ms[upcoming - 2].bearing_before_deg).truncatingRemainder(dividingBy: 360))
        guard min(change, 360 - change) >= 150 else { return next }
        let head = "Head back the way you came"
        let alone = SpokenPrompt(text: head, audible: !muted && !alertsOnly)
        guard let next else { return alone }
        guard next.text.hasPrefix("In ") || next.text.hasPrefix("Continue ") else { return next }  // a turn that is due now comes first
        return Double((head + " " + next.text).split(separator: " ").count) / 2.7 <= room_s ? SpokenPrompt(text: head + ". " + next.text, audible: next.audible) : alone
    }

    static let namedWithin_m = 200.0
    private var departed = false  // the way to start was said, or its moment passed; a reroute does not bring it back
    static let departWithin_m = 40.0

    /// "Head north on State Street" as the drive starts, or `words` when the app knows a street to drive toward (`SetOffWords`), ahead of what there is to say about the first turn. Nothing when that
    /// turn's next prompt is due before the words are out (`room_s`): it is the direction then. When the start and a farther prompt do not
    /// both fit, the start is said alone and the turn comes at its own point.
    private mutating func departing(_ start: Maneuver, words: String?, upcoming: Int, driven_m: Double, room_s: Double, then next: SpokenPrompt?) -> SpokenPrompt? {
        guard !departed else { return next }
        departed = true
        guard !halted, upcoming == 1, driven_m < Self.departWithin_m, start.type == "depart", words != nil || !start.road.isEmpty else { return next }
        let head = VoicePrompt.speakable(words ?? VoicePrompt.brief(start.instruction))
        func fits(_ s: String) -> Bool { Double(s.split(separator: " ").count) / 2.7 <= room_s }
        let alone = SpokenPrompt(text: head, audible: !muted && !alertsOnly)
        guard let next else { return fits(head) ? alone : nil }
        guard next.text.hasPrefix("In ") || next.text.hasPrefix("Continue ") else { return next }
        let both = head + ". " + next.text
        if fits(both) { return SpokenPrompt(text: both, audible: next.audible) }
        return fits(head) ? alone : next
    }

    /// Starts over for `route` (a reroute, or the first route): nothing spoken yet, and prompts are allowed again.
    public mutating func reset(for route: Int = -1) { self.route = route; spoken = [:]; toldAt_m = [:]; previewed = []; turnedBack = []; halted = false }

    /// Navigation ended: forget everything, what was said too.
    public mutating func stop() { reset(); said = [:]; departed = false }

    /// Off-route detected (LB-036): no more prompts for the old route, so none is stale when the reroute lands.
    /// The first prompt after `reset(for: newRoute)` (or an update with a new route id) is for the new route.
    public mutating func onOffRoute() { halted = true }

    /// The car is on the route again and no new route is coming (the reroute found no signal or no way): speak it again.
    public mutating func onBackOnRoute() { halted = false }
}
