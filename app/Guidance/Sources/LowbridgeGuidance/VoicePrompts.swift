import Foundation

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
    public static func text(instruction: String, type: String, threshold t: Double, last: Bool, d: Double) -> String {
        let body = speakable(instruction)
        if last || type == "arrive" || type == "arrive_waypoint" { return body }  // "You have arrived at stop 1, Name" (LB-051)
        return "In \(distance(d >= t * 0.8 ? t : d)), " + body.prefix(1).lowercased() + body.dropFirst()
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

    /// Road refs and directions the way a person reads them: "I-40 E" is "I 40 east", "NC-147" is "N C 147", "US-15" is "U S 15".
    public static func speakable(_ s: String) -> String {
        var out = s
        let dirs = ["N": "north", "S": "south", "E": "east", "W": "west"]
        let re = try! NSRegularExpression(pattern: #"\b([A-Z]{1,3})-(\d+[A-Z]?)(?: ([NSEW])\b)?"#)
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            let g = (1...3).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
            let letters = g[0]!.count == 1 ? g[0]! : g[0]!.map(String.init).joined(separator: " ")
            let say = letters + " " + g[1]! + (g[2].map { " " + dirs[$0]! } ?? "")
            out.replaceSubrange(Range(m.range, in: out)!, with: say)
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
        let text = VoicePrompt.text(instruction: instruction, type: type, threshold: t, last: t == ts.last, d: d)
        // LB-077: parked with GPS drift, the car goes off the route, reroutes and is told the same thing again, over and over
        // (each new route starts with nothing spoken). The same sentence on a new route, with the car still where it was said, is not new.
        if let at {
            if let l = said[text], l.route != route, RouteTracker.meters(l.at, at) < Self.repeatRadius_m { return nil }
            said[text] = (route, at)
        }
        return SpokenPrompt(text: text, audible: !muted)
    }

    /// Starts over for `route` (a reroute, or the first route): nothing spoken yet, and prompts are allowed again.
    public mutating func reset(for route: Int = -1) { self.route = route; spoken = [:]; halted = false }

    /// Navigation ended: forget everything, what was said too.
    public mutating func stop() { reset(); said = [:] }

    /// Off-route detected (LB-036): no more prompts for the old route, so none is stale when the reroute lands.
    /// The first prompt after `reset(for: newRoute)` (or an update with a new route id) is for the new route.
    public mutating func onOffRoute() { halted = true }
}
