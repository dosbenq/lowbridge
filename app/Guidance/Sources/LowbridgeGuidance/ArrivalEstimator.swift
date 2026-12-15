import Foundation

/// Live arrival time (LB-053). Pure: feed it the route's remaining time after each fix; it returns a smoothed arrival.
///
/// Remaining time is the sum of the route's step durations still ahead (`GuidanceProgress.remaining_s`). When the route
/// was computed with `cost_model: learned` (speeds.md) those are the learned speeds; otherwise speed limits.
/// Three corrections go on top:
/// - **Speed trend.** Over the last `window_s` seconds, real elapsed time divided by the route's own time for the ground
///   covered, shrunk toward 1 by `prior_s` model seconds so a short stretch cannot swing it. A red light adds real time
///   with no model progress, so it raises the factor for a while. Clamped to `factorRange`. The excess is applied to
///   at most the next `horizon_s` of route (a jam now says little about a highway an hour away).
/// - **Traffic.** `traffic` is a hook for a live source: given the remaining model seconds, return extra delay in seconds.
///   `nil` (the default) is off; no live traffic source exists yet.
/// - **Smoothing.** The shown arrival (an absolute time) moves toward the new estimate by an exponential blend with time
///   constant `tau_s`, and by at most `maxRate` seconds per second. It follows a persistent change within a few minutes
///   and ignores single noisy fixes. A new route (reroute) calls `reset()` and starts again from its own estimate.
public struct ArrivalEstimator {
    public static let window_s = 180.0, prior_s = 60.0, horizon_s = 900.0
    public static let factorRange = 0.6...2.0
    public static let tau_s = 20.0, maxRate = 0.5

    /// Live-traffic hook: remaining model seconds in, extra delay seconds out. Off by default.
    public var traffic: ((Double) -> Double)?
    public private(set) var factor = 1.0
    public private(set) var arrival: Double?  // smoothed arrival, on the caller's clock (seconds)
    private var last: (t: Double, remaining_s: Double)?
    private var samples: [(real: Double, model: Double)] = []  // oldest first, about `window_s` of real time

    public init() {}

    public mutating func reset() { arrival = nil; last = nil; samples = []; factor = 1 }

    /// One fix: `remaining_s` from the tracker at time `t`. Returns the smoothed remaining time at `t`.
    @discardableResult
    public mutating func update(remaining_s: Double, at t: Double) -> Double {
        if let l = last, t > l.t {
            let model = l.remaining_s - remaining_s
            if model >= -1 { samples.append((t - l.t, max(model, 0))) }  // a bigger rise is a new route: ignore the pair
            var real = samples.reduce(0) { $0 + $1.real }
            while real > Self.window_s, samples.count > 1 { real -= samples.removeFirst().real }
            let m = samples.reduce(0) { $0 + $1.model }
            factor = min(max((real + Self.prior_s) / (m + Self.prior_s), Self.factorRange.lowerBound), Self.factorRange.upperBound)
        }
        let extra = (factor - 1) * min(remaining_s, Self.horizon_s) + (traffic?(remaining_s) ?? 0)
        let target = t + max(remaining_s + extra, 0)
        if let a = arrival, let l = last, t > l.t {
            let dt = t - l.t, step = (1 - exp(-dt / Self.tau_s)) * (target - a), cap = Self.maxRate * dt
            arrival = a + min(max(step, -cap), cap)
        } else if arrival == nil || last == nil {
            arrival = target
        }
        last = (t, remaining_s)
        return remaining(at: t)
    }

    /// Smoothed remaining time at `t`, which counts down between fixes (a tunnel, a lost signal).
    public func remaining(at t: Double) -> Double { max((arrival ?? t) - t, 0) }
}
