import Foundation

/// Synthetic drives for the lane-change detector and the lane estimator (LB-070). A vehicle path model (road curvature,
/// lane-change paths, turns, speed) gives the true yaw rate; a phone model turns it into what `CMDeviceMotion` would
/// report (device frame, mount angle, noise, bias, vibration, hand wobble, handling) plus 1 Hz GPS speed.
/// The path model is independent of the detector: lane changes follow a lateral path with a sinusoidal lateral
/// acceleration, and the yaw rate comes from the path's curvature.
public enum SyntheticMotion {
    public enum Maneuver: Sendable {
        case straight(seconds: Double)
        /// Change `lanes` lanes over `seconds`, in one continuous movement.
        case laneChange(LaneChangeDetector.Direction, seconds: Double, lanes: Int = 1)
        /// A road curve turning `degrees` (positive left) at `radius` m, with 3 s easements. With `laneChange`, the car
        /// also changes one lane in that direction over that many seconds in the middle of the curve.
        case curve(degrees: Double, radius: Double, laneChange: (LaneChangeDetector.Direction, Double)? = nil)
        /// A road S-bend: the road itself shifts sideways by `offset` m (positive left) over `length` m. Not a lane change.
        case sBend(offset: Double, length: Double)
        /// A junction turn: slow to `speed`, turn `degrees` (positive left) over `seconds`, speed back up.
        case turn(degrees: Double, seconds: Double, speed: Double)
        /// Change speed linearly to `to` m/s over `seconds`.
        case speed(to: Double, seconds: Double)
    }

    public struct Noise: Sendable {
        public var white = 0.0           // rad/s per axis, per sample (an iPhone gyro is about 0.0004 at 50 Hz; presets use more)
        public var bias = 0.0            // rad/s, constant on every axis (left over after CoreMotion's own calibration)
        public var biasWalk = 0.0        // rad/s per sqrt(s)
        public var vibration = 0.0       // rad/s amplitude, engine and road, 8 to 15 Hz
        public var wobble = 0.0          // rad/s amplitude about the horizontal axes, a hand or a loose mount, 0.5 to 2 Hz
        public var wobbleYaw = 0.0       // rad/s amplitude of the same wobble about the vertical
        public var gravityError = 0.0    // rad, slowly varying tilt error of CoreMotion's gravity estimate
        public var handlingPerMinute = 0.0  // phone picked up or turned: 1 s of about 1.5 rad/s
        public var gpsSpeed = 0.0        // m/s, 1 sigma
        public var laneWander = 0.0      // m: the driver's own weaving inside the lane (three sines in `laneWanderHz`)
        public var laneWanderHz = 0.02...0.12  // an assumption: the real ride measures it
        public init() {}

        public static let none = Noise()
        /// Phone in a dashboard or vent mount.
        public static let mounted: Noise = {
            var n = Noise(); n.white = 0.003; n.bias = 0.002; n.biasWalk = 0.0002; n.vibration = 0.02; n.wobble = 0.01
            n.wobbleYaw = 0.002; n.gravityError = 0.01; n.gpsSpeed = 0.3; n.laneWander = 0.2; return n
        }()
        /// Phone lying in a cup holder or on a seat: more vibration and some slip.
        public static let loose: Noise = {
            var n = mounted; n.vibration = 0.05; n.wobble = 0.04; n.wobbleYaw = 0.006; n.gravityError = 0.03
            n.handlingPerMinute = 0.1; return n
        }()
        /// Phone held in a passenger's hand (the Uber ride).
        public static let handheld: Noise = {
            var n = mounted; n.white = 0.006; n.vibration = 0.03; n.wobble = 0.08; n.wobbleYaw = 0.015
            n.gravityError = 0.05; n.handlingPerMinute = 0.5; n.gpsSpeed = 0.4; return n
        }()
    }

    /// A true lane change in a synthetic drive.
    public struct Truth: Sendable, Equatable, Codable {
        public var start: Double, end: Double
        public var direction: LaneChangeDetector.Direction
        public var lanes: Int
    }

    public struct MotionSample: Sendable {
        public var t: Double
        public var rotationRate: SIMD3<Double>   // rad/s, device frame
        public var gravity: SIMD3<Double>        // g, device frame
    }

    public struct Trace: Sendable {
        public var motion: [MotionSample]
        public var speeds: [(t: Double, speed: Double)]   // 1 Hz GPS speed
        public var truth: [Truth]
        public var trueYawRate: [Double]                  // per motion sample, rad/s, for tests

        /// Detector samples: each motion sample with the latest GPS speed.
        public func detectorSamples() -> [LaneChangeDetector.Sample] {
            var j = -1
            return motion.map { m in
                while j + 1 < speeds.count, speeds[j + 1].t <= m.t { j += 1 }
                return LaneChangeDetector.Sample(t: m.t, rotationRate: m.rotationRate, gravity: m.gravity,
                                                 speed: j >= 0 ? speeds[j].speed : nil)
            }
        }
    }

    /// Builds a drive. `mount` is the phone's attitude in the car as (roll, pitch, yaw) in radians.
    public static func make(_ maneuvers: [Maneuver], speed v0: Double, hz: Double = 50, noise: Noise = .none,
                            mount: SIMD3<Double> = .zero, laneWidth: Double = 3.6, seed: UInt64 = 1) -> Trace {
        var rng = SyntheticMotion.Random(seed: seed)
        let dt = 1 / hz
        // 1. True yaw rate (world vertical, positive left) and speed, per sample.
        var yaw: [Double] = [], speed: [Double] = [], truth: [Truth] = []
        var v = v0
        func emit(_ w: Double) { yaw.append(w); speed.append(v) }
        for m in maneuvers {
            let t0 = Double(yaw.count) * dt
            switch m {
            case .straight(let s):
                for _ in 0..<Int((s * hz).rounded()) { emit(0) }
            case .speed(let to, let s):
                let n = Int((s * hz).rounded()), from = v
                for i in 0..<n { v = from + (to - from) * Double(i + 1) / Double(n); emit(0) }
            case .laneChange(let dir, let s, let lanes):
                let w = Double(lanes) * laneWidth * (dir == .left ? 1 : -1)
                emitShift(offset: w, length: v * s, v: v, dt: dt, emit: emit)
                truth.append(Truth(start: t0, end: t0 + s, direction: dir, lanes: lanes))
            case .sBend(let offset, let length):
                emitShift(offset: offset, length: length, v: v, dt: dt, emit: emit)
            case .curve(let degrees, let radius, let change):
                let total = abs(degrees) * .pi / 180, sign: Double = degrees >= 0 ? 1 : -1
                let wMax = v / radius
                var ramp = 3.0, hold = total / wMax - ramp
                if hold < 0 { ramp = total / wMax; hold = 0 }
                let n = Int(((2 * ramp + hold) * hz).rounded())
                let first = yaw.count
                for i in 0..<n {
                    let t = Double(i) * dt
                    let f = t < ramp ? t / ramp : (t < ramp + hold ? 1 : max(0, (2 * ramp + hold - t) / ramp))
                    emit(sign * wMax * f)
                }
                if let (dir, s) = change {  // added on top of the curve's yaw rate, centred in the curve
                    var extra: [Double] = []
                    emitShift(offset: laneWidth * (dir == .left ? 1 : -1), length: v * s, v: v, dt: dt) { extra.append($0) }
                    let at = first + max(0, (n - extra.count) / 2)
                    for (k, w) in extra.enumerated() where at + k < yaw.count { yaw[at + k] += w }
                    let ts = t0 + Double(at - first) * dt
                    truth.append(Truth(start: ts, end: ts + s, direction: dir, lanes: 1))
                }
            case .turn(let degrees, let s, let turnSpeed):
                let from = v
                for i in 0..<Int(3 * hz) { v = from + (turnSpeed - from) * Double(i + 1) / (3 * hz); emit(0) }
                let total = degrees * .pi / 180
                let n = Int((s * hz).rounded())
                for i in 0..<n {
                    let phase: Double = 2 * Double.pi * (Double(i) + 0.5) / Double(n)
                    emit(total / s * (1 - cos(phase)))
                }
                for i in 0..<Int(4 * hz) { v = turnSpeed + (from - turnSpeed) * Double(i + 1) / (4 * hz); emit(0) }
            }
        }

        // 2. The phone: mount rotation, noise, handling.
        let rot = rotation(mount)
        var motion: [MotionSample] = []
        motion.reserveCapacity(yaw.count)
        var walk = SIMD3<Double>(repeating: 0)
        var tilt = SIMD3<Double>(repeating: 0)
        let ph = (0..<6).map { _ in rng.uniform() * 2 * .pi }
        let wobbleHz = 0.5 + 1.5 * rng.uniform(), vibHz = 8 + 7 * rng.uniform()
        // Lane wander: y = sum a sin(2 pi f t + p); yaw rate = y'' / v.
        let wander = (0..<3).map { _ in (f: rng.uniform(noise.laneWanderHz.lowerBound, noise.laneWanderHz.upperBound), p: rng.uniform() * 2 * .pi) }
        var handlingLeft = 0.0
        var handlingAxis = SIMD3<Double>(1, 0, 0)
        for i in 0..<yaw.count {
            let t = Double(i) * dt
            var w = SIMD3<Double>(0, 0, yaw[i])  // world frame: x right, y forward, z up
            if noise.laneWander > 0, speed[i] > 1 {
                for c in wander {
                    let om = 2 * .pi * c.f
                    w.z -= noise.laneWander / 3 * om * om * sin(om * t + c.p) / speed[i]
                }
            }
            if noise.wobble > 0 {
                let a: Double = 2 * Double.pi * wobbleHz * t
                w.x += noise.wobble * sin(a + ph[0])
                w.y += noise.wobble * sin(0.83 * a + ph[1])
                w.z += noise.wobbleYaw * sin(1.21 * a + ph[2])
            }
            if noise.handlingPerMinute > 0 {
                if handlingLeft <= 0, rng.uniform() < noise.handlingPerMinute / 60 * dt {
                    handlingLeft = 1
                    handlingAxis = normalize(SIMD3(rng.gaussian(), rng.gaussian(), 0.3 * rng.gaussian()))
                }
                if handlingLeft > 0 { w += 1.5 * handlingAxis; handlingLeft -= dt }
            }
            var device = rot.transpose * w
            if noise.vibration > 0 {
                let a: Double = 2 * Double.pi * vibHz * t  // split up: one expression is too slow to type-check
                let vib = SIMD3<Double>(sin(a + ph[3]), sin(1.13 * a + ph[4]), sin(0.91 * a + ph[5]))
                device += noise.vibration * vib
            }
            if noise.biasWalk > 0 {
                let g = SIMD3<Double>(rng.gaussian(), rng.gaussian(), rng.gaussian())
                walk += (noise.biasWalk * dt.squareRoot()) * g
            }
            device += SIMD3(repeating: noise.bias) + walk
            if noise.white > 0 {
                let g = SIMD3<Double>(rng.gaussian(), rng.gaussian(), rng.gaussian())
                device += noise.white * g
            }
            if noise.gravityError > 0 {  // slow random tilt error, bounded
                let g = SIMD3<Double>(rng.gaussian(), rng.gaussian(), 0)
                tilt += (0.05 * dt.squareRoot()) * g
                tilt = simd_clamp(tilt, -noise.gravityError, noise.gravityError)
            }
            let gWorld = rotation(tilt) * SIMD3<Double>(0, 0, -1)
            motion.append(MotionSample(t: t, rotationRate: device, gravity: rot.transpose * gWorld))
        }

        // 3. GPS speed at 1 Hz.
        var speeds: [(t: Double, speed: Double)] = []
        var k = 0.0
        while k < Double(yaw.count) * dt {
            let i = min(yaw.count - 1, Int(k * hz))
            speeds.append((k, max(0, speed[i] + noise.gpsSpeed * rng.gaussian())))
            k += 1
        }
        return Trace(motion: motion, speeds: speeds, truth: truth, trueYawRate: yaw)
    }

    /// A sideways shift along the road: lateral position y(x) = W (x/L - sin(2 pi x/L) / 2 pi), so the lateral
    /// acceleration is a sine; the yaw rate is v times the path curvature.
    static func emitShift(offset w: Double, length l: Double, v: Double, dt: Double, emit: (Double) -> Void) {
        let n = max(1, Int((l / v / dt).rounded()))
        for i in 0..<n {
            let x = (Double(i) + 0.5) / Double(n) * l
            let y1 = w / l * (1 - cos(2 * .pi * x / l))
            let y2 = w / l * (2 * .pi / l) * sin(2 * .pi * x / l)
            emit(v * y2 / pow(1 + y1 * y1, 1.5))
        }
    }

    /// Rotation matrix from (roll about y, pitch about x, yaw about z), applied yaw * pitch * roll.
    static func rotation(_ a: SIMD3<Double>) -> Matrix3 {
        let (cr, sr) = (cos(a.x), sin(a.x)), (cp, sp) = (cos(a.y), sin(a.y)), (cy, sy) = (cos(a.z), sin(a.z))
        let roll = Matrix3(rows: [SIMD3(cr, 0, sr), SIMD3(0, 1, 0), SIMD3(-sr, 0, cr)])
        let pitch = Matrix3(rows: [SIMD3(1, 0, 0), SIMD3(0, cp, -sp), SIMD3(0, sp, cp)])
        let yawM = Matrix3(rows: [SIMD3(cy, -sy, 0), SIMD3(sy, cy, 0), SIMD3(0, 0, 1)])
        return yawM * (pitch * roll)
    }

    static func normalize(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let n = (v * v).sum().squareRoot(); return n > 0 ? v / n : SIMD3(1, 0, 0)
    }

    static func simd_clamp(_ v: SIMD3<Double>, _ lo: Double, _ hi: Double) -> SIMD3<Double> {
        SIMD3(min(max(v.x, lo), hi), min(max(v.y, lo), hi), min(max(v.z, lo), hi))
    }

    /// A 3x3 matrix (rows), enough for the mount rotation without simd's platform types.
    struct Matrix3 {
        var rows: [SIMD3<Double>]
        static func * (a: Matrix3, v: SIMD3<Double>) -> SIMD3<Double> {
            SIMD3((a.rows[0] * v).sum(), (a.rows[1] * v).sum(), (a.rows[2] * v).sum())
        }
        static func * (a: Matrix3, b: Matrix3) -> Matrix3 {
            let bt = b.transpose
            return Matrix3(rows: a.rows.map { r in SIMD3((r * bt.rows[0]).sum(), (r * bt.rows[1]).sum(), (r * bt.rows[2]).sum()) })
        }
        var transpose: Matrix3 {
            Matrix3(rows: [SIMD3(rows[0].x, rows[1].x, rows[2].x), SIMD3(rows[0].y, rows[1].y, rows[2].y),
                           SIMD3(rows[0].z, rows[1].z, rows[2].z)])
        }
    }
}

extension SyntheticMotion {
    /// SplitMix64 with Box-Muller: the same drives on every platform for a given seed.
    public struct Random: Sendable {
        private var state: UInt64
        public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
        public mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        /// In [0, 1).
        public mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
        public mutating func uniform(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * uniform() }
        public mutating func gaussian() -> Double {
            let u = max(uniform(), 1e-12), w = uniform()
            return (-2 * log(u)).squareRoot() * cos(2 * .pi * w)
        }
    }
}
