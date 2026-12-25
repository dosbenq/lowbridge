import Foundation
import LowbridgeEngine

/// Three additions to the turn-by-turn voice, apart from `VoicePrompter`'s timing: the light or stop sign at a turn, the arrival
/// side ahead of time, and "Rerouting". Pure logic on plain values. The coaching rule holds: a cue only names what the map knows,
/// never counts lights, and never says it is safe to go.

/// "At the light, turn left onto Main Street": only when the map has a signal or a stop sign at the turn itself.
public enum JunctionCue {
    public enum Control: Equatable {
        case light, stopSign
        public var phrase: String { self == .light ? "At the light" : "At the stop sign" }
        var feature: String { self == .light ? "traffic_signals" : "stop" }
    }
    /// Said only this close to the turn: farther out, "at the light" could be taken for a light the driver reaches first.
    public static let near_m = 300.0
    /// Where a signal counts as this turn's, around the maneuver point: the stop line before the junction, or the node just past
    /// its middle (the second carriageway of a wide road).
    public static let signalBefore_m = 30.0, signalAfter_m = 25.0
    /// A stop sign counts only before the turn: one past it belongs to another approach or to the next corner.
    public static let stopBefore_m = 30.0, stopAfter_m = 3.0

    /// The control at `at_m` (metres from the route start), and where its first mapped node is. nil: none, or both a signal and a
    /// stop sign (the map does not say which one the driver meets). `features` are the engine's `road_features`, which already
    /// leave out signs that face the other way.
    public static func control(_ features: [RoadFeature], at at_m: Double) -> (control: Control, from_m: Double)? {
        func first(_ c: Control, _ before: Double, _ after: Double) -> Double? {
            features.filter { $0.type == c.feature && $0.distance_m >= at_m - before && $0.distance_m <= at_m + after }.map(\.distance_m).min()
        }
        switch (first(.light, signalBefore_m, signalAfter_m), first(.stopSign, stopBefore_m, stopAfter_m)) {
        case (let l?, nil): return (.light, l)
        case (nil, let s?): return (.stopSign, s)
        default: return nil
        }
    }

    /// Turns and keeps only. An on-ramp counts when the instruction is itself a turn ("Turn left onto the ramp").
    static func eligible(_ m: Maneuver) -> Bool {
        ["turn", "keep", "fork"].contains(m.type) || (m.type == "on_ramp" && m.instruction.hasPrefix("Turn "))
    }

    /// `instruction` (the sentence about maneuver `step`, chained or not) with "At the light, " or "At the stop sign, " in front when
    /// the car is `toStep_m` from the turn, near enough, the control is mapped there, and the car meets no other of its kind first.
    /// Otherwise `instruction` as it was.
    public static func phrase(_ instruction: String, maneuvers ms: [Maneuver], step: Int, features: [RoadFeature]?, toStep_m d: Double) -> String {
        guard d <= near_m, step > 0, step < ms.count, eligible(ms[step]), let features, !instruction.isEmpty else { return instruction }
        let at = ms[..<step].reduce(0) { $0 + $1.distance_m }
        guard let c = control(features, at: at) else { return instruction }
        // nearer the turn before this one than this turn: it is that junction's, and the car is already through it
        let before = at - ms[step - 1].distance_m
        if step > 1, abs(c.from_m - before) < abs(c.from_m - at) { return instruction }
        // another light (or stop sign) still between the car and this junction: "the light" would mean that one
        let car = at - d - 10
        if features.contains(where: { $0.type == c.control.feature && $0.distance_m >= car && $0.distance_m < c.from_m - RoadWarnings.mergeWithin_m }) {
            return instruction
        }
        // "At the end of the road" gives way to the light or sign: one "At the …" is enough to hear
        let body = instruction.hasPrefix("At the end of the road, ") ? String(instruction.dropFirst("At the end of the road, ".count)) : instruction
        return c.control.phrase + ", " + body.prefix(1).lowercased() + body.dropFirst()
    }
}

/// "In a quarter mile, your destination will be on the right": once per route, on the last leg, when the side is known.
public struct ArrivalAheadCue {
    /// Distance to the destination at which it may be said. Nearer than this, the arrival prompt says the side itself.
    public static let farthest_m = 420.0, nearest_m = 150.0
    /// Seconds kept clear before the arrival prompt, and after the turn that began the leg.
    public static let roomBefore_s = 6.0, settleAfter_s = 5.0
    /// Slower than this the car is parked or waiting: nothing to announce ahead.
    public static let minSpeed_mps = 1.5
    private var route: Int?
    private var saidAt: GeoPoint?  // kept across routes: a parked phone that reroutes over and over is not told again (LB-077)

    public init() {}

    /// Once per fix while the arrival is the upcoming maneuver. `toStep_m` is then the distance to the destination; `legLength_m`
    /// and `legSpeed` are those of the leg that leads there. `busy`: something is being spoken (tried again on a later fix).
    public mutating func update(route: Int, side: StreetSide?, toStep_m d: Double, legLength_m: Double, legSpeed: Double, speed_mps v: Double,
                                at: GeoPoint, busy: Bool, muted: Bool, alertsOnly: Bool, metric: Bool) -> SpokenPrompt? {
        guard let side, self.route != route, !busy, v >= Self.minSpeed_mps, d <= Self.farthest_m, d >= Self.nearest_m,
              let atArrival = VoicePrompt.stages(type: "arrive", legSpeed: legSpeed, speed: v).last?.distance_m,
              d - atArrival >= v * Self.roomBefore_s, legLength_m - d >= v * Self.settleAfter_s else { return nil }
        self.route = route
        if let s = saidAt, RouteTracker.meters(s, at) < VoicePrompter.repeatRadius_m { return nil }
        saidAt = at
        let text = "In \(metric ? MetricSpeech.distance(d) : VoicePrompt.distance(d)), your destination will be on the \(side.word)"
        return SpokenPrompt(text: text, audible: !muted && !alertsOnly)
    }

    /// Navigation ended: forget what was said.
    public mutating func reset() { self = ArrivalAheadCue() }
}

/// "Rerouting", once when the car leaves a route, and not again while the reroutes of a parked or drifting phone follow each other.
public struct RerouteCue {
    public static let line = "Rerouting"
    /// Said again only after the car has moved this far from where it was last said, and this long after.
    public static let quietRadius_m = VoicePrompter.repeatRadius_m, quietTime_s = 20.0
    private var route: Int?  // the route whose off-route was last seen: every later off fix of it is silent
    private var last: (at: GeoPoint, time: Double)?

    public init() {}

    /// Each time off-route is confirmed (every fix until the new route lands). `now`: seconds on any steady clock.
    public mutating func offRoute(route: Int, at: GeoPoint, now: Double, muted: Bool, alertsOnly: Bool, line: String = Self.line) -> SpokenPrompt? {
        guard self.route != route else { return nil }
        self.route = route
        if let l = last, RouteTracker.meters(l.at, at) < Self.quietRadius_m || now - l.time < Self.quietTime_s { return nil }
        last = (at, now)
        return SpokenPrompt(text: line, audible: !muted && !alertsOnly)
    }

    /// Navigation ended: forget what was said.
    public mutating func reset() { self = RerouteCue() }
}
