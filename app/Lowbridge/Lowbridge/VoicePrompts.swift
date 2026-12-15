import Foundation

/// What to say and when (LB-028). Pure functions of plain values, so `app/scripts/voice_prompts_test.sh` can run them on the Mac.
enum VoicePrompt {
    /// Prompt distances in meters, farthest first; the last one is "at the turn" (no distance in the sentence).
    /// Chosen by the speed of the leg that leads to the maneuver (m/s): highway, arterial, city street.
    static func thresholds(legSpeed v: Double) -> [Double] {
        v >= 20 ? [3219, 805, 200] : v >= 11 ? [805, 120] : [250, 60]
    }

    /// Thresholds to speak now for a maneuver `d` meters ahead. `spoken` holds the ones already used; the rest are
    /// marked used too, but only the nearest of the ones that are due is spoken (after a short leg, say, the 2 mi prompt is skipped), and not even that when the next one is within 25%.
    static func due(thresholds ts: [Double], spoken: inout Set<Double>, d: Double) -> Double? {
        let due = ts.filter { d <= $0 && !spoken.contains($0) }
        spoken.formUnion(due)
        if let next = ts.first(where: { $0 < d }), d < next * 1.25, !spoken.contains(next) { return nil }  // the next one is about to be due
        return due.last
    }

    /// "In half a mile, take exit 4A toward Chapel Hill Street"; at the turn (the last threshold) just the instruction.
    static func text(instruction: String, type: String, threshold t: Double, last: Bool, d: Double) -> String {
        let body = speakable(instruction)
        if last || type == "arrive" { return body }
        return "In \(distance(d >= t * 0.8 ? t : d)), " + body.prefix(1).lowercased() + body.dropFirst()
    }

    /// Spoken distance: "2 miles", "half a mile", "a quarter mile", "800 feet".
    static func distance(_ m: Double) -> String {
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
    static func speakable(_ s: String) -> String {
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
