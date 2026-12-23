import Foundation
import LowbridgeEngine

/// NAV-23b: rerouting obeys the tiles' Cache-Control max-age. TomTom's terms let a result be kept only that long (60 s), and a matched
/// overlay or a delay worked out from a tile is a result of it: past `expires` the app goes back to typical speeds, and the next refresh
/// (every 60 s while driving) brings fresh ones.
public enum TrafficExpiry {
    /// The overlay to send now, its age brought up to date, or nil once its max-age has run out.
    public static func current(_ o: TrafficOverlay, observed: Double, expires: Double, now: Double) -> TrafficOverlay? {
        guard now < expires else { return nil }
        var t = o; t.age_s = max(0, (now - observed).rounded())
        return t
    }
}

/// Whether the car is moving, for the refresh loop: traffic is refreshed only while there is an active route and the car has moved along
/// it (30 m in the last minute); a parked car or one stuck at a long light costs no requests and its traffic data runs out.
public struct TrafficRefreshGate {
    public var window_s = 60.0, minMove_m = 30.0
    private var samples: [(t: Double, along: Double)] = []
    public init() {}

    /// The distance driven along the route at `now`.
    public mutating func note(along_m: Double, now: Double) {
        samples.append((now, along_m))
        samples.removeAll { now - $0.t > window_s * 2 }
    }

    /// Moved at least `minMove_m` along the route over the last `window_s`. With less than the window of history (the drive just began)
    /// it is true: the first refresh is not held back.
    public func moving(now: Double) -> Bool {
        guard let first = samples.first, let last = samples.last else { return true }
        if now - first.t < window_s { return true }
        let ref = samples.last { now - $0.t >= window_s } ?? first
        return last.along - ref.along >= minMove_m
    }
}
