import Foundation
import LowbridgeEngine

/// What to say and when (LB-028). Pure functions of plain values; no AVFoundation, so `swift test` covers them.
public enum VoicePrompt {
    /// Prompt distances in meters, farthest first; the last one is "at the turn" (no distance in the sentence).
    /// Chosen by the speed of the leg that leads to the maneuver (m/s): highway, arterial, city street.
    public static func thresholds(legSpeed v: Double) -> [Double] {
        v >= 20 ? [3219, 805, 200] : v >= 11 ? [805, 120] : [250, 60]
    }

    /// Thresholds to speak now for a maneuver `d` meters ahead. `spoken` holds the ones already used; the rest are
    /// marked used too, but only the nearest of the ones that are due is spoken (after a short leg, say, the 2 mi prompt is skipped), and not even that when the next one is within 25%.
    public static func due(thresholds ts: [Double], spoken: inout Set<Double>, d: Double) -> Double? {
        let due = ts.filter { d <= $0 && !spoken.contains($0) }
        spoken.formUnion(due)
        if let next = ts.first(where: { $0 < d }), d < next * 1.25, !spoken.contains(next) { return nil }  // the next one is about to be due
        return due.last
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
        if mi >= 0.4 { return "half a mile" }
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
        if let r = out.range(of: #"(?<=exit )(\d+)([A-Z])-([A-Z])\b"#, options: .regularExpression) {
            let parts = out[r].split(separator: "-"), n = parts[0]
            out.replaceSubrange(r, with: "\(n.dropLast()) \(n.last!) through \(parts[1])")
        }
        return out
    }

    /// Two maneuvers close together are said as one: "turn right onto Main Street, then turn left onto 2nd Avenue" (US-25). `gap_m` is the
    /// distance between them (`distance_m` of the first). Close is what the car covers in about 10 s at the leg's speed, between 120 and 300 m.
    /// Not before the arrival (it says itself), and not after a maneuver that has no road to name.
    public static func chained(_ first: Maneuver, next: Maneuver?, legSpeed: Double) -> String {
        guard let n = next, !["arrive", "arrive_waypoint", "depart"].contains(n.type), !["arrive", "arrive_waypoint"].contains(first.type),
              first.distance_m <= min(max(legSpeed * 10, 120), 300) else { return first.instruction }
        return first.instruction + ", then " + n.instruction.prefix(1).lowercased() + n.instruction.dropFirst()
    }

    /// "Continue on I-90 for 25 miles": said once after a maneuver when the next one is far off (`minimum_m`), so a long highway leg is not silent.
    public static let reassureAfter_m = 10_000.0
    /// The road to name on a long leg: its first ref ("US-89": what the signs along a rural highway say) over a local street name that only holds in town.
    public static func legRoad(_ m: Maneuver) -> String {
        guard let r = m.ref.split(separator: ";").first.map({ String($0).trimmingCharacters(in: .whitespaces) }), !r.isEmpty else { return m.road }
        return r.replacingOccurrences(of: #"^([A-Z]{1,3}) (?=\d)"#, with: "$1-", options: .regularExpression)
    }

    public static func reassurance(road: String, remaining_m: Double) -> String? {
        guard !road.isEmpty, remaining_m >= reassureAfter_m else { return nil }
        let mi = Int((remaining_m / 1609.344).rounded())
        return "Continue on \(road) for \(mi) miles"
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
    private var spoken: [Int: Set<Double>] = [:]  // thresholds used, by maneuver (the snap can step back across a corner)
    private var said: [String: (route: Int, at: GeoPoint)] = [:]  // each sentence used up, by text: the route and where it was said (LB-077)
    /// A reroute that says a sentence again within this distance of where it was said is a stationary reroute loop
    /// (a parked phone drifts tens of meters, and each reroute starts from a different drifted fix).
    public static let repeatRadius_m = 150.0

    public init() {}

    /// Once per fix. A new route (a reroute) starts with nothing spoken. Returns the prompt due now, if any.
    public mutating func update(route: Int, step: Int, type: String, instruction: String, legSpeed: Double, toStep_m d: Double, at: GeoPoint? = nil) -> SpokenPrompt? {
        if self.route != route { reset(for: route) }
        if halted { return nil }
        let ts = VoicePrompt.thresholds(legSpeed: legSpeed)
        guard let t = VoicePrompt.due(thresholds: ts, spoken: &spoken[step, default: []], d: d) else { return nil }
        if (type == "arrive" || type == "arrive_waypoint") && t != ts.last { return nil }  // the destination and each stop are announced once, on arrival (LB-058, LB-051)
        let text = VoicePrompt.text(instruction: instruction, type: type, threshold: t, last: t == ts.last, d: d, metric: metric)
        // LB-077: parked with GPS drift, the car goes off the route, reroutes and is told the same thing again, over and over
        // (each new route starts with nothing spoken). The same sentence on a new route, with the car still where it was said, is not new.
        if let at {
            if let l = said[text], l.route != route, RouteTracker.meters(l.at, at) < Self.repeatRadius_m { return nil }
            said[text] = (route, at)
        }
        return SpokenPrompt(text: text, audible: !muted && (!alertsOnly || type == "arrive" || type == "arrive_waypoint"))
    }

    private var reassured: Set<Int> = []
    /// Once per fix: "Continue on I-90 for 25 miles" at the start of a long leg, once per maneuver (the leg's road is the previous maneuver's).
    public mutating func reassure(route: Int, step: Int, road: String, toStep_m d: Double, legLength_m: Double) -> SpokenPrompt? {
        if self.route != route { reset(for: route) }
        guard !halted, !reassured.contains(step), legLength_m >= VoicePrompt.reassureAfter_m, d >= legLength_m - 600 else { return nil }  // only just after the maneuver before it
        reassured.insert(step)
        guard let t = VoicePrompt.reassurance(road: road, remaining_m: d) else { return nil }
        return SpokenPrompt(text: VoicePrompt.speakable(t), audible: !muted)
    }

    /// Starts over for `route` (a reroute, or the first route): nothing spoken yet, and prompts are allowed again.
    public mutating func reset(for route: Int = -1) { self.route = route; spoken = [:]; reassured = []; halted = false }

    /// Navigation ended: forget everything, what was said too.
    public mutating func stop() { reset(); said = [:] }

    /// Off-route detected (LB-036): no more prompts for the old route, so none is stale when the reroute lands.
    /// The first prompt after `reset(for: newRoute)` (or an update with a new route id) is for the new route.
    public mutating func onOffRoute() { halted = true }
}
