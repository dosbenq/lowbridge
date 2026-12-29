// Break reminders on long drives (docs/product/break-reminders.md). The app knows only how long it has seen the car driving
// without a real stop, never how the driver feels, and says no more than that. Pure values; the app's `BreakReminder` speaks.
import Foundation

/// How long the car has been driving since its last real stop, and whether a reminder is owed. Kept across drives and
/// relaunches, so ending the route for a two-minute stop does not start it over. Times are a fix's seconds since 1970;
/// no position is kept.
public struct BreakClock: Codable, Equatable, Sendable {
    /// Driving this long without a real stop earns a reminder, and another after this long again (Highway Code rule 91: every two hours).
    public static let every_s = 2 * 3600.0
    /// Standing this long, or not being seen driving for this long, is a break: the clock starts again.
    public static let realStop_s = 10 * 60.0
    /// A fix is the car driving from this speed up (a walk round a rest area is not), when the fix is this good.
    public static let moving_mps = 3.0, goodAccuracy_m = 50.0
    /// This many driving fixes in a row, so that one jump of a parked phone's GPS does not cut a rest in two.
    static let movingFixes = 3

    private var since: Double?      // when this stretch of driving began
    private var lastDrove = 0.0
    private var saidAt: Double?     // the last reminder of this stretch
    private var run = 0             // driving fixes in a row
    private var lastFix = 0.0

    public init() {}

    /// Once per real fix (not a dead-reckoned one).
    public mutating func note(at t: Double, speed_mps: Double, accuracy_m: Double) {
        let gap = t - lastFix
        lastFix = t
        guard speed_mps >= Self.moving_mps, accuracy_m >= 0, accuracy_m <= Self.goodAccuracy_m else { run = 0; return }
        run = gap > 30 ? 1 : run + 1  // "in a row" means close in time too
        guard run >= Self.movingFixes else { return }
        // A clock that ran back (a replayed drive) starts over too.
        if since == nil || t - lastDrove >= Self.realStop_s || t < lastDrove - 60 { since = t; saidAt = nil }
        lastDrove = t
    }

    /// Seconds of driving on this stretch, short stops included; 0 after a real stop.
    public func driving_s(at t: Double) -> Double {
        guard let since, t - lastDrove < Self.realStop_s else { return 0 }
        return max(t - since, 0)
    }

    /// A reminder is owed, and the car is being driven right now.
    public func due(at t: Double, every_s: Double = BreakClock.every_s) -> Bool {
        guard t - lastDrove < 60, driving_s(at: t) >= every_s else { return false }
        return saidAt.map { t - $0 >= every_s } ?? true
    }

    /// The reminder was said: the next one is a whole stretch away, however late this one came.
    public mutating func reminded(at t: Double) { saidAt = t }
}

/// A freeway exit ahead, reduced to what a break needs (from `ExitStops` in app/AlongRoute).
public struct BreakExit: Equatable, Sendable {
    public var along_m: Double
    public var number: String
    public var serviceArea, rest, gas, food: Bool
    public init(along_m: Double, number: String, serviceArea: Bool = false, rest: Bool = false, gas: Bool = false, food: Bool = false) {
        self.along_m = along_m; self.number = number; self.serviceArea = serviceArea; self.rest = rest; self.gas = gas; self.food = food
    }
}

/// The place the reminder names: the next rest area or service area, else the next exit with gas or food.
public enum BreakStop {
    /// Nearer than this there is no time to hear the sentence and move over.
    static let minAhead_m = 1500.0, minAhead_s = 30.0

    public static func pick(_ exits: [BreakExit], doneM: Double, speed_mps: Double) -> BreakExit? {
        let from = doneM + max(minAhead_m, speed_mps * minAhead_s)
        let ahead = exits.filter { $0.along_m >= from }.sorted { $0.along_m < $1.along_m }
        return ahead.first { $0.rest || $0.serviceArea } ?? ahead.first { $0.gas || $0.food }
    }
}

public enum BreakText {
    /// "You've been driving for 2 hours, so a break is a good idea. The next rest area is about 12 minutes ahead."
    /// `stop_s`: driving time to `stop`.
    public static func line(driving_s: Double, stop: BreakExit?, stop_s: Double = 0) -> String {
        let lead = "You've been driving for \(howLong(driving_s)), so a break is a good idea."
        guard let stop else { return lead }
        let min = max(2, Int((stop_s / 60).rounded()))
        let away = "about \(min) minutes ahead"
        let number = VoicePrompt.speakable(stop.number.isEmpty ? "" : "exit \(stop.number)")
        if stop.serviceArea { return lead + " The next service area is \(away)." }
        if stop.rest { return lead + (number.isEmpty ? " The next rest area is \(away)." : " The next rest area is at \(number), \(away).") }
        let has = stop.gas && stop.food ? "gas and food" : stop.gas ? "gas" : "food"
        if number.isEmpty { return lead + " The next exit with \(has) is \(away)." }
        return lead + " Exit \(number.dropFirst(5)), \(away), has \(has)."
    }

    /// To the nearest half hour: "2 hours", "2 and a half hours". Under three quarters of an hour (a test setting), "a while".
    static func howLong(_ s: Double) -> String {
        let halves = Int((s / 1800).rounded())
        if halves < 2 { return "a while" }
        if halves == 2 { return "an hour" }
        if halves == 3 { return "an hour and a half" }
        return halves % 2 == 0 ? "\(halves / 2) hours" : "\(halves / 2) and a half hours"
    }
}

/// Whether now is a moment for the reminder: a long sentence that nothing needs to hurry.
public enum BreakMoment {
    /// How long the sentence takes to say, about.
    public static let talk_s = 9.0
    /// Out of the last turn this far before anything that is not about driving.
    static let settled_m = 300.0, settled_s = 12.0
    /// With less driving than this left, the destination is the break.
    public static let nearEnd_s = 20 * 60.0

    /// While navigating. `toStep_m`: to the next maneuver that is spoken about; `driven_m`: since the last one; `legSpeed`: as
    /// the turn voice plans it; `warning_m`: to the nearest road warning ahead that would be spoken.
    public static func quiet(toStep_m: Double, driven_m: Double, legSpeed: Double, speed_mps v: Double, warning_m: Double?) -> Bool {
        guard v >= BreakClock.moving_mps, driven_m >= max(settled_m, v * settled_s),
              RoadWarningAnnouncer.turnQuiet(toStep_m: toStep_m, legSpeed: legSpeed, speed_mps: v, clearBefore: talk_s + 4) else { return false }
        return clear(warning_m, speed_mps: v)
    }

    /// Free drive: no turns, only the warnings.
    public static func clear(_ warning_m: Double?, speed_mps v: Double) -> Bool {
        v >= BreakClock.moving_mps && (warning_m.map { $0 > v * (talk_s + 8) } ?? true)
    }
}
