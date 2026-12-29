import Foundation

/// Spoken road warnings (LB-041), apart from the turn prompts of `VoicePrompter`: a warning never talks over a turn
/// instruction. It is held while a turn prompt is due within `clearBefore_s` or was crossed less than `clearAfter_s` ago
/// (the turn thresholds of `VoicePrompt.thresholds`), and while anything is being spoken (the app passes `busy`). A held
/// warning is tried again on later fixes until it is less than `latest_s` ahead; then it is dropped, never spoken late.
/// A turn prompt that falls due while a warning plays cuts it (the turn path replaces what is speaking).
public struct RoadWarningAnnouncer {
    public var enabled = true                  // the "Spoken road warnings" setting
    public var muted = false                   // the voice mute switch: consumed and logged, not audible
    public var coached: Set<RoadWarning.Kind> = []  // kinds `MomentCoach` tells the driver about: not spoken here too
    private var said = Set<String>()           // `placeKey`s already spoken: survives reroutes, so a place is said once
    public static let clearBefore_s = 8.0, clearAfter_s = 5.0, latest_s = 4.0
    /// A car still too fast this close to a slow-down spot is told once more; a first alert closer than `nearSaid_s` counts as it.
    public static let near_s = 10.0, nearSaid_s = 14.0
    /// Kinds worth a spoken alert. Signals, stop and give-way signs and speed humps are too frequent in town to speak.
    public static let spoken: Set<RoadWarning.Kind> = [.railCrossing, .hazard, .speedCamera, .speedDrop, .policeSeen, .roadReport, .schoolZone, .height, .width, .length, .weight, .axleLoad, .curve]

    public init() {}

    /// Once per fix with what is in view (`Selection.inView`; nothing in the lane stage but a tight limit). `toStep_m`,
    /// `legSpeed`: the turn prompt schedule; `speed_mps`: how fast the car closes on both. Returns the alert to say now, if any:
    /// the nearest warning worth saying that was not said yet.
    public mutating func update(_ sel: RoadWarnings.Selection, traveled_m t: Double, toStep_m d: Double, legSpeed: Double, speed_mps: Double,
                                busy: Bool, metric: Bool = false, measured_mps: Double? = nil, margin: Int = 5) -> SpokenPrompt? {
        guard enabled else { return nil }
        let v = max(speed_mps, 3)
        // "Over" is only ever judged on the GPS speed, never on the road's.
        let over = { (w: RoadWarning) in SlowDown.over(w, speed_mps: measured_mps, margin: margin) }
        let todo = sel.inView.filter {
            // A lower limit is only worth saying to a car that is faster than it.
            !coached.contains($0.kind) && (Self.spoken.contains($0.kind) || $0.emphasis != .normal) && ($0.kind != .speedDrop || over($0)) && !said.contains($0.placeKey)
        }
        for w in todo where (w.at_m - t) / v < Self.latest_s { said.insert(w.placeKey) }  // too late to be useful: dropped
        let quiet = !busy && Self.turnQuiet(toStep_m: d, legSpeed: legSpeed, speed_mps: v)
        if let w = todo.first(where: { !said.contains($0.placeKey) }), quiet {
            said.insert(w.placeKey)
            if (w.at_m - t) / v <= Self.nearSaid_s { said.insert(w.placeKey + "#near") }
            return SpokenPrompt(text: Self.text(w, distance_m: max(w.at_m - t, 0), metric: metric), audible: !muted)
        }
        let near = sel.inView.first {
            let s = ($0.at_m - t) / v
            return $0.kind.isSlowDown && over($0) && s <= Self.near_s && s >= Self.latest_s && said.contains($0.placeKey) && !said.contains($0.placeKey + "#near")
        }
        guard let w = near, quiet else { return nil }
        said.insert(w.placeKey + "#near")
        return SpokenPrompt(text: Self.nearText(w), audible: !muted)
    }

    /// "Slow to 35. Speed camera just ahead."
    public static func nearText(_ w: RoadWarning) -> String {
        "Slow to \(w.limit ?? 0). " + (w.kind == .speedCamera ? "Speed camera" : w.kind == .policeSeen ? "Police reported" : "Lower limit") + " just ahead."
    }

    /// No turn prompt due in the next `clearBefore_s`, none crossed in the last `clearAfter_s`, and the car is not in the turn itself.
    public static func turnQuiet(toStep_m d: Double, legSpeed: Double, speed_mps v: Double, clearBefore: Double = clearBefore_s) -> Bool {
        let ts = VoicePrompt.stages(legSpeed: legSpeed, speed: v, lanes: true).map(\.distance_m)  // farthest first; the half-mile lane prompt too
        if let atTurn = ts.last, d < atTurn { return false }  // in the turn: the next maneuver's first prompt follows at once
        if let next = ts.first(where: { $0 < d }), (d - next) / v < clearBefore { return false }
        if let last = ts.last(where: { $0 >= d }), (last - d) / v < clearAfter_s { return false }
        return true
    }

    /// Navigation ended: forget what was said.
    public mutating func reset() { said = [] }

    /// "Railroad crossing in 800 feet"; "Low clearance, 12 feet, in a quarter mile"; "Route avoids a 12 foot clearance on West Chapel Hill Street".
    public static func text(_ w: RoadWarning, distance_m: Double, metric: Bool = false) -> String {
        let when = distance_m < 30 ? "ahead" : "in " + VoicePrompt.distance(distance_m)
        if w.emphasis == .avoided { return "Route avoids a \(name(w.kind).lowercased()) on \(VoicePrompt.speakable(w.road))" }
        if w.kind == .curve {  // "Sharp curve left in 800 feet, slow to 25"
            return (w.emphasis == .tight ? "Sharp curve " : "Curve ") + w.detail + " " + when + ", slow to \(RoadWarningFormat.speed(w.value ?? 0, metric: metric))"
        }
        if w.kind == .speedDrop { return "Speed limit drops to \(w.limit ?? 0) \(when)" }
        if let r = w.report {  // "Police reported in a quarter mile, not confirmed. Limit 35"
            return ReportText.spoken(r.kind) + " " + when + ", " + ReportText.sureness(r) + (w.kind.isEnforcement ? w.limit.map { ". Limit \($0)" } ?? "" : "")
        }
        let limit = w.kind.isEnforcement ? w.limit.map { ". Limit \($0)" } ?? "" : ""
        var s = name(w.kind)
        if w.kind == .hazard, !w.detail.isEmpty { s = "Hazard, " + w.detail.replacingOccurrences(of: "_", with: " ") }
        if w.kind.isLimit, let v = w.value { s += ", " + RoadWarningFormat.spokenValue(w.kind, v, metric: metric) + "," }
        return s + " " + when + limit
    }

    static func name(_ k: RoadWarning.Kind) -> String {
        switch k {
        case .railCrossing: "Railroad crossing"
        case .hazard: "Hazard"
        case .speedCamera: "Speed camera"
        case .speedDrop: "Lower speed limit"
        case .policeSeen: "Police report"
        case .roadReport: "Road report"
        case .schoolZone: "School zone"
        case .height: "Low clearance"
        case .width: "Width limit"
        case .length: "Length limit"
        case .weight: "Weight limit"
        case .axleLoad: "Axle weight limit"
        case .curve: "Curve"
        case .stop: "Stop sign"
        case .giveWay: "Yield sign"
        case .signals: "Traffic signals"
        case .calming: "Speed bump"
        }
    }
}

/// Limit values as signs and voices put them: US signs in feet and inches and short tons, elsewhere metres and tonnes.
public enum RoadWarningFormat {
    /// A speed in the unit the road posts, to the nearest 5 (an advisory speed is a round number on a sign): 25 mph, 40 km/h.
    public static func speed(_ mps: Double, metric: Bool) -> Int { Int((mps * (metric ? 3.6 : 2.236936) / 5).rounded()) * 5 }

    public static func sign(_ k: RoadWarning.Kind, _ v: Double, metric: Bool) -> String {
        switch k {
        case .weight, .axleLoad: return metric ? trim(v / 1000) + " t" : trim(v / 907.18474) + " T"
        default:
            if metric { return metres(v) + " m" }
            let inches = Int((v / 0.0254).rounded())  // nearest inch: the graph keeps whole cm, cut down from the posted feet and inches
            return "\(inches / 12)′\(inches % 12)″"
        }
    }

    public static func spokenValue(_ k: RoadWarning.Kind, _ v: Double, metric: Bool) -> String {
        switch k {
        case .weight, .axleLoad: return metric ? trim(v / 1000) + " tonnes" : trim(v / 907.18474) + " tons"
        default:
            if metric { return metres(v) + " meters" }
            let inches = Int((v / 0.0254).rounded()), ft = inches / 12, inch = inches % 12
            return "\(ft) feet" + (inch > 0 ? " \(inch) inches" : "")
        }
    }

    /// Centimetres, rounded down (a clearance is never shown higher than posted): 3.65, 4.1, 4.
    static func metres(_ x: Double) -> String {
        let cm = Int((x * 100 + 1e-6).rounded(.down))
        return cm % 100 == 0 ? "\(cm / 100)" : cm % 10 == 0 ? String(format: "%.1f", Double(cm) / 100) : String(format: "%.2f", Double(cm) / 100)
    }

    static func trim(_ x: Double) -> String {
        let r = (x * 10).rounded() / 10
        return r.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(r))" : "\(r)"
    }
}
