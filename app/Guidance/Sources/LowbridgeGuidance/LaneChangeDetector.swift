import Foundation

/// Lane changes from the phone's gyroscope (LB-070, concept UI-5). Pure Swift, no CoreMotion: the app feeds it
/// `CMDeviceMotion` rotation rate and gravity plus the GPS speed, and replays of a motion log feed it the same way.
///
/// Method (see `results/m8/LB-070.md` and `docs/interfaces/lane_change.md`):
/// 1. Yaw rate about the vertical: the rotation rate projected on the gravity direction, so the phone's mount angle
///    does not matter. Positive is counter-clockwise seen from above (turning left).
/// 2. Smoothed, minus a slow baseline that follows steady road curvature (frozen while a candidate is open).
/// 3. A candidate opens when the residual yaw rate stays above `onRate`; from then on the heading relative to the road
///    (theta) and the lateral shift (integral of v sin theta) are integrated from where the swing started.
/// 4. It closes when theta comes back near zero and the yaw rate is quiet: a lane change is an S-shaped swing (two
///    opposite yaw-rate lobes) with no net heading change and a sideways shift of about one lane (two for a double change).
///    Turns (heading beyond `maxHeading`), curves (no return within `maxDuration`), S-bends of the road (shift too large),
///    phone handling (`disturbance`) and slow driving are rejected.
///
/// Feed one sample at a time with `push`; it returns an event about `quietHold` seconds after the swing ends.
public struct LaneChangeDetector: Sendable {
    public enum Direction: String, Codable, Sendable { case left, right }

    /// One motion sample. `yawRate` is rad/s about the vertical, positive turning left. `speed` is the latest GPS speed
    /// (m/s), nil when not known. `disturbance` is the rotation rate about the horizontal axes (rad/s): large when the
    /// phone is picked up or turned in the hand.
    public struct Sample: Sendable {
        public var t: Double
        public var yawRate: Double
        public var speed: Double?
        public var disturbance: Double

        public init(t: Double, yawRate: Double, speed: Double?, disturbance: Double = 0) {
            self.t = t; self.yawRate = yawRate; self.speed = speed; self.disturbance = disturbance
        }

        /// From `CMDeviceMotion`: `rotationRate` (rad/s, device frame) and `gravity` (any unit, device frame, pointing down).
        public init(t: Double, rotationRate r: SIMD3<Double>, gravity g: SIMD3<Double>, speed: Double?) {
            let (yaw, other) = LaneChangeDetector.split(rotationRate: r, gravity: g)
            self.init(t: t, yawRate: yaw, speed: speed, disturbance: other)
        }
    }

    /// A detected lane change. `lateral` is the estimated sideways shift in metres (positive to the left);
    /// `lanes` is 1, or 2 for one continuous double change. `confidence` (0...1) says how well the swing fits a lane change:
    /// the estimator (LB-069) can use it as the probability that the change happened.
    public struct Event: Sendable, Equatable, Codable {
        public var start: Double
        public var end: Double
        public var direction: Direction
        public var lanes: Int
        public var lateral: Double
        public var peakHeading: Double
        public var confidence: Double
        /// When the event was reported (the sample that closed it), seconds on the same clock.
        public var reportedAt: Double
    }

    /// Why a candidate swing was not reported. Counted in `rejected`, for tuning and the eval.
    public enum Rejection: String, Codable, Sendable, CaseIterable {
        case tooShort, tooLong, notReturned, curve, turn, shiftTooSmall, shiftTooLarge, disturbed, slow
    }

    public struct Config: Sendable {
        public var laneWidth = 3.6           // m, US lane
        public var minSpeed = 6.0            // m/s (about 13 mph): below this, lane changes are not looked for
        public var smoothing = 0.4           // s, time constant of the yaw-rate low-pass
        public var baselineTau = 6.0         // s, time constant of the curvature baseline
        public var onRate = 0.006            // rad/s (0.34 deg/s): residual yaw rate that opens a candidate
        public var onHold = 0.3              // s above onRate before it opens
        public var returnFraction = 0.4      // theta back under this share of its peak counts as returned
        public var quietHold = 0.6           // s returned and quiet before the event closes
        public var giveUp = 4.0              // s with theta held still away from zero: the heading changed (fork, ramp, bend)
        public var minDuration = 1.5         // s
        public var maxDuration = 15.0        // s
        public var maxLobe = 7.0             // s of yaw rate on one side: longer is the start of a road curve
        public var minHeading = 0.006        // rad: smaller peaks are noise
        public var settle = 3.0              // s: a candidate whose heading has not passed 2 x minHeading by then is dropped
        public var maxHeading = 0.40         // rad (23 deg): larger is a turn
        public var minShift = 0.55           // lane widths
        public var maxShift = 2.6            // lane widths
        public var maxDisturbance = 0.6      // rad/s about the horizontal axes: the phone is being handled
        public var disturbanceHold = 2.0     // s ignored after handling
        public var history = 4.0             // s kept to find where a swing started
        public var warmUp = 2.0              // s after the first sample or a gap: the baseline settles, nothing opens
        public init() {}
    }

    public let config: Config
    public private(set) var rejected: [Rejection: Int] = [:]
    /// The latest rejections with the candidate's start time (at most 100), for tuning on recorded rides.
    public private(set) var recentRejections: [(start: Double, why: Rejection)] = []

    private struct Point { var t, dt, r, v, w, b: Double }  // w: smoothed yaw rate, b: baseline then
    private struct Candidate {
        var start: Double
        var theta = 0.0, lateral = 0.0, peak = 0.0
        var quiet = 0.0, still = 0.0
        var lobeSign = 0.0, lobe = 0.0
        init(start: Double, lobeSign: Double) { self.start = start; self.lobeSign = lobeSign }
    }

    private var lastT: Double?
    private var smoothed = 0.0
    private var baseline: Double?
    private var speed: Double?
    private var history: [Point] = []
    private var onTime = 0.0
    private var candidate: Candidate?
    private var holdUntil = -Double.infinity
    private var warmUntil = -Double.infinity
    private var cooling = false            // after a turn or curve: wait for a quiet yaw rate
    private var coolQuiet = 0.0

    public init(config: Config = Config()) { self.config = config }

    /// Splits a device-frame rotation rate into the part about the vertical (positive turning left) and the size of the rest.
    public static func split(rotationRate r: SIMD3<Double>, gravity g: SIMD3<Double>) -> (yaw: Double, other: Double) {
        let n = (g * g).sum().squareRoot()
        guard n > 1e-6 else { return (0, (r * r).sum().squareRoot()) }
        let up = -g / n
        let yaw = (r * up).sum()
        let rest = r - yaw * up
        return (yaw, (rest * rest).sum().squareRoot())
    }

    /// Feeds one sample (in time order). Returns a lane change when one has just been confirmed.
    public mutating func push(_ s: Sample) -> Event? {
        defer { lastT = s.t }
        if let v = s.speed { speed = v }
        guard let last = lastT, s.t > last, s.t - last <= 0.5 else {  // the first sample, or a gap in the data
            if lastT == nil || s.t - lastT! > 0.5 {
                reset(keepBaseline: false)
                smoothed = s.yawRate
                baseline = s.yawRate
                warmUntil = s.t + config.warmUp
            }
            return nil
        }
        let dt = s.t - last
        smoothed += (s.yawRate - smoothed) * (1 - exp(-dt / config.smoothing))
        if s.t < warmUntil {
            baseline! += (smoothed - baseline!) * (1 - exp(-dt / 0.5))
            return nil
        }

        if s.disturbance > config.maxDisturbance {
            if candidate != nil { reject(.disturbed) }
            reset(keepBaseline: true)
            holdUntil = s.t + config.disturbanceHold
            return nil
        }
        let v = speed ?? 0
        if v < config.minSpeed || s.t < holdUntil {
            if candidate != nil { reject(v < config.minSpeed ? .slow : .disturbed) }
            reset(keepBaseline: true)
            baseline! += (smoothed - baseline!) * (1 - exp(-dt / config.baselineTau))
            return nil
        }
        let r = smoothed - baseline!

        if cooling {  // after a turn or a curve: follow the new yaw rate until it settles
            baseline! += (smoothed - baseline!) * (1 - exp(-dt / 1.0))
            coolQuiet = abs(smoothed - baseline!) < config.onRate ? coolQuiet + dt : 0
            if coolQuiet >= 1.0 { cooling = false; coolQuiet = 0; baseline = smoothed }
            return nil
        }

        guard var c = candidate else {
            if abs(r) < config.onRate {
                baseline! += (smoothed - baseline!) * (1 - exp(-dt / config.baselineTau))
            }
            history.append(Point(t: s.t, dt: dt, r: r, v: v, w: smoothed, b: baseline!))
            while let first = history.first, s.t - first.t > config.history { history.removeFirst() }
            onTime = abs(r) >= config.onRate ? onTime + dt : 0
            if onTime >= config.onHold { open(sign: r > 0 ? 1 : -1) }
            return nil
        }

        c.theta += r * dt
        c.lateral += v * sin(c.theta) * dt
        if abs(c.theta) > abs(c.peak) { c.peak = c.theta }
        candidate = c
        let duration = s.t - c.start

        if abs(c.theta) > config.maxHeading { reject(.turn); startCooling(); return nil }
        if duration > config.maxDuration { reject(.tooLong); startCooling(); return nil }

        if abs(r) > config.onRate / 2 {
            let sign: Double = r > 0 ? 1 : -1
            if sign == c.lobeSign { c.lobe += dt } else { c.lobeSign = sign; c.lobe = dt }
            candidate = c
            if c.lobe > config.maxLobe {  // a curve began: take its yaw rate as the new baseline
                reject(.curve)
                history.removeAll(); onTime = 0
                baseline = smoothed
                return nil
            }
        }
        let quiet = abs(r) < config.onRate
        // Back near zero, or past it (an S whose first lobe was partly missed overshoots a little).
        let returned = abs(c.peak) >= config.minHeading
            && (abs(c.theta) <= config.returnFraction * abs(c.peak) || c.theta * c.peak < 0)
        c.quiet = quiet && returned ? c.quiet + dt : 0
        c.still = abs(r) < config.onRate / 3 && !returned ? c.still + dt : 0
        candidate = c
        if c.quiet >= config.quietHold { return close(at: s.t) }
        if duration > config.settle && abs(c.peak) < 2 * config.minHeading {  // noise opened it: no swing came
            candidate = nil; history.removeAll(); onTime = 0
            return nil
        }
        if c.still >= config.giveUp {
            if abs(c.peak) >= config.minHeading { reject(.notReturned) }
            startCooling()
        }
        return nil
    }

    private mutating func open(sign: Double) {
        // Walk back to where this lobe began (the residual left zero), so the integrals cover the whole swing.
        // Noise near zero would stop a sample-by-sample walk early, so the walk looks at the mean over about 0.3 s.
        var i = history.count - 1
        var window: [Double] = []
        while i > 0 {
            window.append(history[i - 1].r * sign)
            if window.count > 15 { window.removeFirst() }
            if window.reduce(0, +) / Double(window.count) <= config.onRate * 0.25 { break }
            i -= 1
        }
        if i > 0 { i = min(history.count - 1, i + window.count / 2) }  // back to the middle of the window that ended the walk
        // The baseline drifted a little toward the swing before it opened: go back to its value where the swing began.
        baseline = history[i].b
        var c = Candidate(start: history[i].t - history[i].dt, lobeSign: sign)
        for p in history[i...] {
            c.theta += (p.w - baseline!) * p.dt
            c.lateral += p.v * sin(c.theta) * p.dt
            if abs(c.theta) > abs(c.peak) { c.peak = c.theta }
            c.lobe += p.dt
        }
        candidate = c
        history.removeAll()
        onTime = 0
    }

    private mutating func close(at t: Double) -> Event? {
        guard let c = candidate else { return nil }
        candidate = nil
        history.removeAll()
        let end = t - c.quiet
        let duration = end - c.start
        let shift = abs(c.lateral) / config.laneWidth
        if duration < config.minDuration { reject(.tooShort); return nil }
        if shift < config.minShift { reject(.shiftTooSmall); return nil }
        if shift > config.maxShift { reject(.shiftTooLarge); return nil }
        let lanes = shift < 1.6 ? 1 : 2
        let fit = max(0.2, 1 - abs(shift - Double(lanes)) / 0.8)
        let strength = min(1, abs(c.peak) / (3 * config.minHeading))
        return Event(start: c.start, end: end, direction: c.lateral > 0 ? .left : .right, lanes: lanes,
                     lateral: c.lateral, peakHeading: c.peak, confidence: fit * strength, reportedAt: t)
    }

    private mutating func reject(_ why: Rejection) {
        rejected[why, default: 0] += 1
        recentRejections.append((candidate?.start ?? lastT ?? 0, why))
        if recentRejections.count > 100 { recentRejections.removeFirst() }
        candidate = nil
    }

    private mutating func startCooling() {
        candidate = nil
        history.removeAll()
        onTime = 0
        cooling = true
        coolQuiet = 0
    }

    private mutating func reset(keepBaseline: Bool) {
        candidate = nil
        history.removeAll()
        onTime = 0
        cooling = false
        if !keepBaseline { baseline = nil }
    }
}
