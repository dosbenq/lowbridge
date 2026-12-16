// What the driver sees and hears of a Plan (LB-065): the card's lines and the one-sentence read-back.
// Everything here is built from the solver's Plan only: resolved place names, the engine's times, the engine's own conflict
// and option messages. No model text reaches it, so a read-back never states a fact the engine did not compute.
import Foundation

public enum PlanSummary {
    /// "17:05" as "5:05 PM". Anything that is not "HH:MM" comes back unchanged.
    public static func clock12(_ hhmm: String) -> String {
        guard let m = TripTime.minutes(hhmm) else { return hhmm }
        let h = m / 60, min = m % 60
        return String(format: "%d:%02d %@", h % 12 == 0 ? 12 : h % 12, min, h < 12 ? "AM" : "PM")
    }

    /// "42 minutes", "1 hour 5 minutes".
    public static func duration(minutes m: Int) -> String {
        let h = m / 60, r = m % 60
        func n(_ v: Int, _ u: String) -> String { "\(v) \(u)\(v == 1 ? "" : "s")" }
        if h == 0 { return n(r, "minute") }
        return r == 0 ? n(h, "hour") : "\(n(h, "hour")) \(n(r, "minute"))"
    }

    /// "Gas, Shell on Main St": a stop's row on the card: the matched name, and for a stop along the route what it adds.
    public static func stopLine(_ s: PlannedStop) -> String {
        guard s.where == .on_the_way, let d = s.detour_min, d >= 0.5 else { return s.place.name }
        return "\(s.place.name), adds \(Int(d.rounded())) min"
    }

    /// The spare-minutes line ("12 min to spare", "5 min late"); nil without a deadline.
    public static func spareLine(_ plan: Plan) -> String? {
        guard let d = plan.deadline else { return nil }
        if d.spare_min < 0 { return "\(-d.spare_min) min late" }
        return "\(d.spare_min) min to spare"
    }

    /// The first thing the driver must fix, from the engine's conflicts (nil when the plan is clean).
    public static func problem(_ plan: Plan) -> PlanConflict? { plan.conflicts.first }

    /// One sentence, spoken after the plan is shown. `nil` when there is no destination to say.
    public static func readBack(_ plan: Plan) -> String? {
        if plan.status == .needs_input { return plan.conflicts.first.map { "I need more from you. \(sentence($0.message))" } }
        guard let dest = plan.destination, let arrive = plan.arrive else {
            return plan.conflicts.first.map { "I could not plan that. \(sentence($0.message))" }
        }
        var s = "To \(dest.name)"
        let names = plan.stops.map(\.place.name)
        if !names.isEmpty { s += " with " + list(names) }
        if let t = plan.total { s += ", \(duration(minutes: t.minutes))" }
        s += ", arriving at \(clock12(arrive))"
        if let d = plan.deadline {
            s += d.spare_min < 0 ? ", \(-d.spare_min) minutes late" : ", \(d.spare_min) minutes to spare"
        }
        s += "."
        if let c = plan.conflicts.first { s += " " + sentence(c.message) }
        return s
    }

    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + ", and " + items.last!
        }
    }

    private static func sentence(_ s: String) -> String { s.hasSuffix(".") ? s : s + "." }
}

extension TripRequest {
    /// A request from the voice parser's JSON (destination, stops, explicit times; app.lowbridge VoiceParser): what the driver
    /// said, plus `avoid` from the app's settings (speech never sets it). Throws when the JSON does not decode or the request is invalid.
    public static func fromSpoken(_ json: Data, avoid: [Avoid]) throws -> TripRequest {
        var r = try JSONDecoder().decode(TripRequest.self, from: json)
        // issue 115: speech gives the destination, stops and explicit times only; the rest comes from the app
        r.origin = nil; r.vehicle = nil; r.fuel_range_mi = nil; r.order = .best; r.day = .today
        r.avoid = Array(Set(avoid)).sorted()
        let errs = r.validate()
        guard errs.isEmpty, r.destination != nil else { throw TripEditError.invalid(errs.isEmpty ? ["no destination"] : errs) }
        return r.canonical
    }
}
