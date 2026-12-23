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

/// Whether the car counts as parked, for the refresh loop (and the map layer while a route is active). A car stuck in a jam creeps or stops
/// for minutes, and that is exactly when its traffic data is needed, so the car is *parked* only once it has been still for `still_s`
/// (10 minutes: no advance of `minMove_m` (30 m) along the route in that time). Until then traffic keeps refreshing. The loop stops
/// anyway when the route ends (arrival).
public struct TrafficRefreshGate {
    public var still_s = 600.0, minMove_m = 30.0
    private var samples: [(t: Double, along: Double)] = []
    public init() {}

    /// The distance driven along the route at `now`.
    public mutating func note(along_m: Double, now: Double) {
        samples.append((now, along_m))
        samples.removeAll { now - $0.t > still_s * 2 }
    }

    /// False only when the car has been still for `still_s`. With less than that much history (the drive just began) it is true.
    public func moving(now: Double) -> Bool {
        guard let first = samples.first, let last = samples.last else { return true }
        if now - first.t < still_s { return true }
        let ref = samples.last { now - $0.t >= still_s } ?? first
        return last.along - ref.along >= minMove_m
    }
}
