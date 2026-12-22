import Foundation
import LowbridgeEngine

/// Positioning that survives bad GPS (NAV-17, US-24): tunnels, urban canyons, parking structures. Pure logic on plain values and a clock
/// the caller passes (seconds, the fixes' own), so `swift test` covers it; the app feeds it every fix and a 1 Hz timer while it is needed.
///
/// - A fix is *used* only when its accuracy is good and it is a plausible next position (a canyon's multipath puts a fix a block away
///   with a good-looking accuracy). A fix that is not used is as if none came.
/// - After `dropout_s` with no used fix, at a speed worth continuing (`minSpeed_mps`), the position is *approximate*: the keeper says how
///   far the car has gone since the last used fix, at the speed it had; the caller moves that far along the road or route. This lasts
///   `maxDeadReckon_s`; after that the position is *lost* (the car stays where the last estimate put it, nothing is invented).
/// - On recovery the first good fix is taken when it is close to where the estimate has the car; a far one has to be confirmed by a
///   second fix near it, so one stray fix does not move the car (and cannot start a reroute).
public struct PositionKeeper: Equatable {
    public struct Config: Equatable {
        public var maxAccuracy_m = 65.0
        public var dropout_s = 2.5
        public var maxDeadReckon_s = 60.0
        public var minSpeed_mps = 3.0
        /// A fix this far beyond what the speed allows is not plausible (m), and recovery fixes within this of the estimate are taken at once.
        public var slack_m = 120.0
        /// Fixes in a row that agree with each other (within `agree_m`) are believed even when they are far from where the car should be.
        public var confirm = 4, agree_m = 40.0
        public init() {}
    }
    public enum State: Equatable { case live, approximate, lost }
    public enum Intake: Equatable {
        case use                                   // a good fix: position and speed are the car's
        case ignore(Reason)                        // as if no fix came
        public enum Reason: Equatable { case accuracy, implausible, unconfirmed }
    }
    /// How far the car is taken to have driven since the last used fix.
    public struct Advance: Equatable {
        public var elapsed_s: Double, distance_m: Double, speed_mps: Double, course_deg: Double?
    }

    public var config = Config()
    public private(set) var state = State.live
    public private(set) var last: (t: Double, lat: Double, lon: Double, speed: Double, course: Double?)?
    private var candidate: (lat: Double, lon: Double, n: Int, t: Double)?
    private var speeds: [Double] = []
    /// The most recent estimate's distance since the last used fix (to hold position when lost).
    public private(set) var driven_m = 0.0

    public init() {}
    public static func == (a: Self, b: Self) -> Bool { a.config == b.config && a.state == b.state && a.driven_m == b.driven_m }

    /// Forget everything (a new drive, a route started).
    public mutating func reset() { state = .live; last = nil; candidate = nil; speeds = []; driven_m = 0 }

    /// One call per real fix. `accuracy_m` negative or nil is "invalid" (CoreLocation).
    /// `expected`: where the road or route puts the car now when the keeper is approximate (the caller's last estimate), for the recovery test.
    public mutating func accept(lat: Double, lon: Double, speed_mps: Double?, course_deg: Double?, accuracy_m: Double?, t: Double,
                                expected: (lat: Double, lon: Double)? = nil) -> Intake {
        guard let a = accuracy_m, a >= 0, a <= config.maxAccuracy_m else { return .ignore(.accuracy) }
        let v = speed_mps.flatMap { $0 >= 0 ? $0 : nil }
        if let l = last {
            let dt = max(t - l.t, 0.001), d = MapMatcher.meters(l.lat, l.lon, lat, lon)
            let near: Bool
            if state == .live { near = d <= max(l.speed, v ?? 0, 5) * dt * 1.3 + config.slack_m + 2 * a }
            else if state == .approximate, let e = expected { near = MapMatcher.meters(e.lat, e.lon, lat, lon) <= config.slack_m + 2 * a + 0.1 * driven_m }
            else { near = true }  // lost: nothing says where the car should be, the first good fix is believed
            if !near {
                // far from where the car should be: believed only when the fixes agree with each other
                // (a car moves between fixes: they agree within the distance it covers, not just a fixed radius)
                if let c = candidate, MapMatcher.meters(c.lat, c.lon, lat, lon) <= max(config.agree_m, 1.5 * max(l.speed, v ?? 0) * max(t - c.t, 0.5)) {
                    candidate = (lat, lon, c.n + 1, t)
                    if c.n + 1 < config.confirm { return .ignore(.unconfirmed) }
                } else { candidate = (lat, lon, 1, t); return .ignore(state == .live ? .implausible : .unconfirmed) }
            }
        }
        candidate = nil
        last = (t, lat, lon, v ?? last?.speed ?? 0, course_deg.flatMap { $0 >= 0 ? $0 : nil } ?? last?.course)
        if let v { speeds.append(v); if speeds.count > 3 { speeds.removeFirst() } }
        state = .live; driven_m = 0
        return .use
    }

    /// The clock, once a second while needed. nil: nothing to estimate (live, stopped, or lost).
    public mutating func tick(now: Double) -> Advance? {
        guard let l = last else { return nil }
        let elapsed = now - l.t
        guard elapsed >= config.dropout_s else { return nil }
        // the speed the car had: the last used fix's, as long as it was moving; a parked car has no dead reckoning
        let v = l.speed
        guard v >= config.minSpeed_mps else { return nil }
        if elapsed > config.maxDeadReckon_s { state = .lost; return nil }
        state = .approximate
        driven_m = v * elapsed
        return Advance(elapsed_s: elapsed, distance_m: driven_m, speed_mps: v, course_deg: l.course)
    }

    /// Whether the position on screen is an estimate.
    public var approximate: Bool { state == .approximate }
}

/// A point `distance` metres along a polyline, for dead reckoning on a route.
public struct PolylinePath {
    public let points: [GeoPoint]
    private let cum: [Double]
    public init(_ points: [GeoPoint]) {
        self.points = points
        var c = [0.0]
        for i in 1..<max(points.count, 1) { c.append(c[i - 1] + RouteTracker.meters(points[i - 1], points[i])) }
        cum = points.isEmpty ? [] : c
    }
    public var length_m: Double { cum.last ?? 0 }
    /// Distance along the line of the point nearest `p`.
    public func along(_ p: GeoPoint) -> Double {
        guard points.count >= 2 else { return 0 }
        var best = (d: Double.infinity, at: 0.0)
        let cosLat = cos(p.latitude * .pi / 180)
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            let ax = (a.longitude - p.longitude) * 111_320 * cosLat, ay = (a.latitude - p.latitude) * 110_574
            let bx = (b.longitude - p.longitude) * 111_320 * cosLat, by = (b.latitude - p.latitude) * 110_574
            let dx = bx - ax, dy = by - ay, len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(-(ax * dx + ay * dy) / len2, 0), 1) : 0
            let d = hypot(ax + t * dx, ay + t * dy)
            if d < best.d { best = (d, cum[i - 1] + t * len2.squareRoot()) }
        }
        return best.at
    }
    /// The point and direction at `distance` along (clamped to the ends).
    public func point(at distance: Double) -> (point: GeoPoint, bearing_deg: Double)? {
        guard points.count >= 2 else { return nil }
        let d = min(max(distance, 0), length_m)
        var i = 1
        while i < points.count - 1 && cum[i] < d { i += 1 }
        let a = points[i - 1], b = points[i], l = cum[i] - cum[i - 1], t = l > 0 ? (d - cum[i - 1]) / l : 0
        return (GeoPoint(latitude: a.latitude + t * (b.latitude - a.latitude), longitude: a.longitude + t * (b.longitude - a.longitude)), RouteTracker.bearing(a, b))
    }
}
