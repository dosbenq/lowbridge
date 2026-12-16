import Foundation
import LowbridgeEngine

/// One simulated location fix: what `CLLocation` would carry, with no CoreLocation so the package builds on Linux (LB-092).
public struct SimulatedFix: Equatable {
    public var point: GeoPoint
    public var course_deg: Double, speed_mps: Double
    public var accuracy_m: Double  // horizontalAccuracy
    public var t: Double           // seconds since the drive started (the simulated clock, not the wall clock)
    public init(point: GeoPoint, course_deg: Double, speed_mps: Double, accuracy_m: Double, t: Double) {
        self.point = point; self.course_deg = course_deg; self.speed_mps = speed_mps; self.accuracy_m = accuracy_m; self.t = t
    }
}

/// GPS-like error added to the simulated fixes. Position error is correlated from fix to fix (like real GPS), not white.
public struct SimulatorNoise: Equatable, Sendable {
    public var position_m = 0.0, speed_mps = 0.0, course_deg = 0.0  // 1 sigma
    public var accuracy_m = 5.0                                      // the horizontalAccuracy reported
    public var seed: UInt64 = 1
    public init() {}
    public static let none = SimulatorNoise()
    /// A phone with a decent sky view.
    public static let gps: SimulatorNoise = {
        var n = SimulatorNoise(); n.position_m = 4; n.speed_mps = 0.3; n.course_deg = 3; n.accuracy_m = 8; return n
    }()
}

/// Drives a planned route as a stream of fixes, one per simulated second (LB-092). The car follows the route line at the
/// road's speed (each leg's distance over its duration, the same figure the voice prompts use), brakes for turns, ramps and
/// the arrival, and reports a course and speed like a phone does. `missNextTurn()` carries on straight at a turn so the
/// app has to reroute; `attach(route:line:)` puts the car on the new route when it does. Pure and deterministic
/// (seeded noise), so the same drive can be replayed in a test and in the app.
public struct RouteSimulator {
    public private(set) var route: Route
    public private(set) var line: [GeoPoint]
    public var noise: SimulatorNoise { didSet { if noise.seed != oldValue.seed { rng = SplitMix(seed: noise.seed) } } }
    public var accel_mps2 = 2.0, decel_mps2 = 2.5, turnSpeed_mps = 5.0
    /// Simulated seconds since the start and the speed.
    public private(set) var time_s = 0.0, speed_mps = 0.0
    /// Distance driven along the route line (while on it).
    public private(set) var distance_m = 0.0
    public private(set) var finished = false
    /// True from a missed turn until `attach` puts the car on a new route.
    public var offRoute: Bool { detour != nil }
    public var total_m: Double { along.last ?? 0 }
    /// Index (into `route.maneuvers`) of the next maneuver ahead of the car.
    public var upcoming: Int { upcoming(after: distance_m) }

    private var along: [Double] = []
    private var missAt: Int?
    private var detour: (point: GeoPoint, bearing: Double, speed: Double)?
    private var rng: SplitMix
    private var err = (e: 0.0, n: 0.0)

    public init(route: Route, line: [GeoPoint], noise: SimulatorNoise = .none) {
        self.route = route; self.line = line; self.noise = noise; rng = SplitMix(seed: noise.seed)
        index()
    }

    private mutating func index() {
        along = [0]
        for i in line.indices.dropFirst() { along.append(along[i - 1] + RouteTracker.meters(line[i - 1], line[i])) }
    }

    // MARK: Controls

    /// The car goes straight on at the next maneuver that is a turn of some kind (not a continue, merge or the arrival).
    /// Returns false when there is none left.
    @discardableResult public mutating func missNextTurn() -> Bool {
        guard detour == nil else { return false }
        let ms = route.maneuvers
        guard let i = ms.indices.dropFirst().first(where: { $0 >= upcoming && Self.isTurn(ms[$0]) }) else { return false }
        missAt = i
        return true
    }

    /// Goes straight on at maneuver `index` (for scripted runs and tests).
    public mutating func miss(maneuver index: Int) { if route.maneuvers.indices.contains(index) { missAt = index } }

    /// Jumps ahead to about 10 s before the upcoming maneuver (the one after, when that is already closer), as a burst of
    /// fixes about 40 m apart: the tracker only looks 150 to 600 m ahead of the last fix, so one big jump would read as off-route.
    public mutating func skipToNextManeuver() -> [SimulatedFix] {
        guard detour == nil, !finished, route.maneuvers.count > 1 else { return [] }
        let ms = route.maneuvers
        let v = max(speed_mps, legSpeed(at: distance_m))
        func goal(_ m: Int) -> Double { max(along[min(ms[m].geometry_index, along.count - 1)] - 10 * v, 0) }
        var m = upcoming
        if goal(m) < distance_m + 30, m + 1 < ms.count { m += 1 }
        let to = max(goal(m), distance_m)
        var out: [SimulatedFix] = []
        while distance_m + 40 < to {
            distance_m += 40; time_s += 40 / v
            out.append(emit(point: pointAt(distance_m), course: courseAt(distance_m), speed: v))
        }
        distance_m = to; time_s += 0
        out.append(emit(point: pointAt(to), course: courseAt(to), speed: v))
        speed_mps = v
        return out
    }

    /// A new route (a reroute, or another one picked): the car is put on its nearest point and drives on from there.
    public mutating func attach(route: Route, line: [GeoPoint]) {
        let here = position
        self.route = route; self.line = line; index()
        missAt = nil; detour = nil; finished = false
        distance_m = nearest(to: here)
    }

    // MARK: Driving

    /// Advances `dt` simulated seconds and returns the fix there; nil once the car has arrived and been reported.
    public mutating func step(dt: Double = 1) -> SimulatedFix? {
        guard !finished, line.count > 1 else { return nil }
        time_s += dt
        if let d = detour {
            speed_mps = approach(speed_mps, d.speed, dt)
            let p = Self.move(d.point, bearing: d.bearing, meters: speed_mps * dt)
            detour = (p, d.bearing, d.speed)
            return emit(point: p, course: d.bearing, speed: speed_mps)
        }
        speed_mps = approach(speed_mps, targetSpeed(), dt)
        var next = distance_m + speed_mps * dt
        if let mi = missAt {
            let at = along[min(route.maneuvers[mi].geometry_index, along.count - 1)]
            if next >= at {  // the turn is here: straight on, along the road just driven
                let p = pointAt(at), b = Self.bearing(pointAt(max(at - 20, 0)), p)
                missAt = nil
                let q = Self.move(p, bearing: b, meters: next - at)
                detour = (q, b, max(legSpeed(at: at), 8))
                distance_m = at
                return emit(point: q, course: b, speed: speed_mps)
            }
        }
        if next >= total_m - 2 { next = total_m; finished = true }
        distance_m = next
        return emit(point: pointAt(next), course: courseAt(next), speed: finished ? 0 : speed_mps)
    }

    // MARK: Speed model

    static func isTurn(_ m: Maneuver) -> Bool { !["depart", "continue", "merge", "new name", "arrive", "arrive_waypoint", "notification"].contains(m.type) }

    private func upcoming(after s: Double) -> Int {
        let ms = route.maneuvers
        return ms.indices.first { along[min(ms[$0].geometry_index, along.count - 1)] > s + 0.5 } ?? max(ms.count - 1, 0)
    }

    /// The leg the car is on: its distance over its duration (as `VoicePrompter`'s leg speed), kept within road speeds.
    private func legSpeed(at s: Double) -> Double {
        let ms = route.maneuvers
        guard let k = ms.indices.last(where: { along[min(ms[$0].geometry_index, along.count - 1)] <= s }), ms[k].duration_s > 0 else { return 10 }
        return min(max(ms[k].distance_m / ms[k].duration_s, 3), 38)
    }

    /// The leg's speed, held down by a braking curve (gentler than the car's own braking, so a 1 s step cannot overshoot it) into each of the next maneuvers that needs it.
    private func targetSpeed() -> Double {
        let ms = route.maneuvers
        var v = legSpeed(at: distance_m)
        for i in upcoming..<min(upcoming + 3, ms.count) where i != missAt {
            let m = ms[i], last = i == ms.count - 1
            guard last || Self.isTurn(m) else { continue }
            let d = max(along[min(m.geometry_index, along.count - 1)] - distance_m, 0)
            let at = last ? 0.0 : turnSpeed_mps
            v = min(v, max((at * at + 1.4 * decel_mps2 * d).squareRoot(), last ? 1.5 : 0))
        }
        return v
    }

    private func approach(_ v: Double, _ target: Double, _ dt: Double) -> Double {
        target > v ? min(v + accel_mps2 * dt, target) : max(v - decel_mps2 * dt, target)
    }

    // MARK: Geometry

    /// Where the car is, noise-free.
    public var position: GeoPoint { detour?.point ?? pointAt(distance_m) }

    public func pointAt(_ s: Double) -> GeoPoint {
        guard line.count > 1 else { return line.first ?? GeoPoint(latitude: 0, longitude: 0) }
        if s <= 0 { return line[0] }
        if s >= along[along.count - 1] { return line[line.count - 1] }
        var lo = 0, hi = along.count - 1
        while hi - lo > 1 { let mid = (lo + hi) / 2; if along[mid] <= s { lo = mid } else { hi = mid } }
        let span = along[hi] - along[lo], t = span > 0 ? (s - along[lo]) / span : 0
        return GeoPoint(latitude: line[lo].latitude + t * (line[hi].latitude - line[lo].latitude),
                        longitude: line[lo].longitude + t * (line[hi].longitude - line[lo].longitude))
    }

    /// Direction of travel at `s`: toward the point 10 m ahead (the last 10 m look back instead).
    public func courseAt(_ s: Double) -> Double {
        let end = along[along.count - 1]
        return s + 10 <= end ? Self.bearing(pointAt(s), pointAt(s + 10)) : Self.bearing(pointAt(max(end - 10, 0)), pointAt(end))
    }

    private func nearest(to p: GeoPoint) -> Double {
        let k = cos(p.latitude * .pi / 180) * 111_195
        var best = (d: Double.infinity, s: 0.0)
        for i in 0..<(line.count - 1) {
            let (ax, ay) = ((line[i].longitude - p.longitude) * k, (line[i].latitude - p.latitude) * 111_195)
            let (bx, by) = ((line[i + 1].longitude - p.longitude) * k, (line[i + 1].latitude - p.latitude) * 111_195)
            let (dx, dy) = (bx - ax, by - ay), len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(-(ax * dx + ay * dy) / len2, 0), 1) : 0
            let d = hypot(ax + t * dx, ay + t * dy)
            if d < best.d - 0.01 { best = (d, along[i] + t * (along[i + 1] - along[i])) }
        }
        return best.s
    }

    static func bearing(_ a: GeoPoint, _ b: GeoPoint) -> Double { RouteTracker.bearing(a, b) }

    static func move(_ p: GeoPoint, bearing: Double, meters: Double) -> GeoPoint {
        let r = bearing * .pi / 180
        return GeoPoint(latitude: p.latitude + meters * cos(r) / 111_195,
                        longitude: p.longitude + meters * sin(r) / (111_195 * cos(p.latitude * .pi / 180)))
    }

    // MARK: Noise

    private mutating func emit(point: GeoPoint, course: Double, speed: Double) -> SimulatedFix {
        var p = point, c = course, v = speed
        if noise.position_m > 0 {
            let a = 0.8, s = noise.position_m * (1 - a * a).squareRoot()
            err = (a * err.e + s * rng.gaussian(), a * err.n + s * rng.gaussian())
            p = GeoPoint(latitude: point.latitude + err.n / 111_195, longitude: point.longitude + err.e / (111_195 * cos(point.latitude * .pi / 180)))
        }
        if noise.speed_mps > 0 && speed > 0 { v = max(speed + noise.speed_mps * rng.gaussian(), 0) }
        if noise.course_deg > 0 { c = (course + noise.course_deg * rng.gaussian() + 360).truncatingRemainder(dividingBy: 360) }
        return SimulatedFix(point: p, course_deg: c, speed_mps: v, accuracy_m: noise.accuracy_m, t: time_s)
    }
}

/// Small seeded generator (SplitMix64), so a noisy drive is the same on every run and platform.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func gaussian() -> Double {  // Box-Muller
        let u = max(uniform(), 1e-12), v = uniform()
        return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}

/// The fixes of a recorded motion log (LB-070) with positions, as a source to replay in the app (LB-092).
public enum RecordedFixes {
    public static func fixes(_ log: MotionLog.Contents) -> [SimulatedFix] {
        log.locations.compactMap { l in
            guard let lat = l.latitude, let lon = l.longitude else { return nil }
            return SimulatedFix(point: GeoPoint(latitude: lat, longitude: lon), course_deg: l.course, speed_mps: l.speed, accuracy_m: l.accuracy, t: l.t)
        }
    }
}
