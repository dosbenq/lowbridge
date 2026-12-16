// Simulated lanes for the route simulator (LB-091). `RouteSimulator` drives on the route line, which has no lanes: the car
// is always in the middle, and a phone in it feels no lane change. This adds both from one script of the true lane: where
// the car is across the road (the fix's sideways offset) and what the phone's gyroscope would report (`SyntheticMotion`,
// LB-070), so a simulated drive exercises the detector and the estimator the way a real drive would.
//
// The script follows the same lane model the estimator uses (`LaneProfile`): lane centres 3.6 m apart around the route line,
// lanes starting and ending where the corridor says. The car starts in the right lane after the anchor (or a random lane
// when the stretch has none), changes lanes at random (0.4 a km) until 1200 m before the maneuver, then moves to a lane that
// takes it. That makes the simulation consistent with the estimator by construction: it shows the wiring and gives
// the confidence it can reach when GPS, detector and map agree with the model. What a real road adds (lane wander, an
// off-centre centreline, a wrong anchor, a phone that moves) is not here: see `results/m8/LB-091.md`.
import Foundation
import LowbridgeEngine

public struct SimulatedLaneDrive {
    public struct Output {
        public var lateral_m: Double        // offset of the car from the route line, positive right: set `RouteSimulator.lateral_m`
        public var samples: [LaneChangeDetector.Sample]  // the phone's motion since the last step (empty when motion is off)
        public var truthLane: Int?          // the lane the car is in (nearest, while changing); nil outside a stretch
        public var truthCount: Int?         // lanes on the road there
    }

    public struct Config {
        public var hz = 50.0                              // motion sample rate
        public var noise = SyntheticMotion.Noise.mounted  // the phone
        public var seed: UInt64 = 1
        public var changeSeconds = 5.0                    // a lane change takes this long
        public var changesPerKm = 0.4                     // random changes before the final moves
        public var wrongAnchor = 0.0                      // chance the car is not in the anchor's lane
        public var laneWidth = 3.6
        public init() {}
    }

    public let profile: LaneProfile
    public let config: Config
    public private(set) var truthLane: Int?
    public private(set) var truthCount: Int?
    /// Lane changes the car made (start time, direction), for the tests.
    public private(set) var made: [(t: Double, direction: LaneChangeDetector.Direction)] = []

    private var rng: SyntheticMotion.Random
    private var zone: Int?
    private var count = 1
    private var nextChange = 0
    private var anchored = true
    private var changing: (t0: Double, from: Int, dir: Int, trace: SyntheticMotion.Trace)?
    private var nextRandom = Double.infinity   // route distance of the next random change
    private var lastChangeEnd = -Double.infinity
    private var jump = 0.0                     // a count change moves the road centre: eased out over a few seconds
    private var last: (t: Double, s: Double)?
    private var steps: UInt64 = 0

    public init(route: Route, config: Config = Config()) {
        profile = LaneProfile(route: route); self.config = config
        rng = SyntheticMotion.Random(seed: config.seed)
    }

    private func center(_ lane: Double, _ n: Int) -> Double { (lane - Double(n - 1) / 2) * config.laneWidth }

    /// Moves the car to route distance `distance_m` at simulated time `time_s` and speed `speed_mps`. With `motion` false
    /// (the app is not sampling the gyroscope) no samples are made.
    public mutating func step(distance_m s: Double, time_s t: Double, speed_mps v: Double, motion: Bool = true) -> Output {
        let dt = last.map { min(max(t - $0.t, 0), 5) } ?? 0
        defer { last = (t, s); steps += 1 }
        let phone = motion ? samples(from: last?.t ?? t, to: t, speed: v) : []  // before the lane change under way is closed out
        if let z = zone, s < profile.zones[z].from_m - 50 || s > profile.zones[z].end_m { zone = nil; truthLane = nil; truthCount = nil; changing = nil }
        if zone == nil { begin(s) }
        var lateral = 0.0
        if let zi = zone, truthLane != nil {
            let z = profile.zones[zi]
            if s < z.at_m {
                // The road changes: lanes start and end where the corridor says (the estimator is told the same).
                while nextChange < z.changes.count, s >= z.changes[nextChange].at_m {
                    let before = center(Double(lane0()), count)
                    switch z.changes[nextChange].change {
                    case .added(let side): count += 1; if side == .left { truthLane = lane0() + 1 }
                    case .ends(let side):
                        if count > 1 {
                            count -= 1
                            truthLane = side == .left ? max(lane0() - 1, 0) : min(lane0(), count - 1)
                        }
                    }
                    jump += before - center(Double(lane0()), count)  // the car has not moved, the road centre has
                    nextChange += 1
                }
                if let a = z.anchor, !anchored, s >= a.at_m {
                    anchored = true
                    let lane = a.side == .right ? count - 1 : 0
                    truthLane = rng.uniform() < config.wrongAnchor ? Int(rng.uniform() * Double(count)) : lane
                }
                // The lane change under way, or the next one to start.
                if let c = changing, t >= c.t0 + config.changeSeconds {
                    truthLane = min(max(c.from + c.dir, 0), count - 1); changing = nil; lastChangeEnd = t
                }
                if changing == nil { plan(z, s: s, t: t, v: v) }
                let base: Double
                if let c = changing {
                    let tau = min(max((t - c.t0) / config.changeSeconds, 0), 1)
                    base = center(Double(c.from), count) + Double(c.dir) * config.laneWidth * (tau - sin(2 * .pi * tau) / (2 * .pi))
                    truthLane = Int((Double(c.from) + Double(c.dir) * tau).rounded())
                } else { base = center(Double(lane0()), count) }
                jump *= exp(-dt / 1.5)
                lateral = base + jump
            } else { truthLane = nil; truthCount = nil; changing = nil }  // on the branch: back on the line
        }
        truthCount = zone != nil && truthLane != nil ? count : nil
        return Output(lateral_m: lateral, samples: phone, truthLane: truthLane, truthCount: truthCount)
    }

    private func lane0() -> Int { truthLane ?? 0 }

    private mutating func begin(_ s: Double) {
        guard let zi = profile.zones.firstIndex(where: { s >= $0.from_m && s < $0.at_m }) else { return }
        let z = profile.zones[zi]
        zone = zi; count = z.count(at: s)
        nextChange = z.changes.firstIndex { $0.at_m > s } ?? z.changes.count
        if let a = z.anchor, a.at_m <= s, s - z.from_m <= 100 {  // started at the anchor: the car is in its lane
            anchored = true
            truthLane = rng.uniform() < config.wrongAnchor ? Int(rng.uniform() * Double(count)) : (a.side == .right ? count - 1 : 0)
        } else {
            truthLane = Int(rng.uniform() * Double(count))
            anchored = z.anchor.map { $0.at_m < s } ?? true  // an anchor behind a car that joined late did not happen; one ahead will
        }
        nextRandom = s - log(max(rng.uniform(), 1e-12)) / config.changesPerKm * 1000
        lastChangeEnd = -Double.infinity
    }

    /// Starts a lane change when one is due: a random one until the final approach, then toward the nearest lane that takes the maneuver.
    private mutating func plan(_ z: LaneProfile.Zone, s: Double, t: Double, v: Double) {
        guard let lane = truthLane, v > 8, t - lastChangeEnd > 6 else { return }
        let mustFrom = max(z.at_m - 1200, z.from_m)
        var dir = 0
        if s >= mustFrom {
            // The wanted lane: the nearest target lane that exists on the road now (a lane that has not started counts as the edge).
            let want = z.targetLanes.map { min($0, count - 1) }.min { abs($0 - lane) < abs($1 - lane) } ?? lane
            dir = want > lane ? 1 : want < lane ? -1 : 0
        } else if s >= nextRandom {
            nextRandom = s - log(max(rng.uniform(), 1e-12)) / config.changesPerKm * 1000
            let options = [-1, 1].filter { lane + $0 >= 0 && lane + $0 < count }
            if !options.isEmpty { dir = options[Int(rng.uniform() * Double(options.count)) % options.count] }
        }
        guard dir != 0 else { return }
        let d: LaneChangeDetector.Direction = dir < 0 ? .left : .right
        let trace = SyntheticMotion.make([.laneChange(d, seconds: config.changeSeconds)], speed: v, hz: config.hz, noise: config.noise,
                                         laneWidth: config.laneWidth, seed: config.seed &+ steps &* 7919)
        changing = (t, lane, dir, trace)
        made.append((t, d))
    }

    /// The phone's samples in (from, to]: quiet driving, with the lane change's own swing where one is under way.
    private func samples(from a: Double, to b: Double, speed v: Double) -> [LaneChangeDetector.Sample] {
        let n = Int(((b - a) * config.hz).rounded())
        guard n > 0 else { return [] }
        let quiet = SyntheticMotion.make([.straight(seconds: Double(n) / config.hz)], speed: v, hz: config.hz, noise: config.noise,
                                         laneWidth: config.laneWidth, seed: config.seed &+ steps &* 104_729)
        return (0..<min(n, quiet.motion.count)).map { k in
            let ts = a + Double(k + 1) / config.hz
            var m = quiet.motion[k]
            if let c = changing, ts >= c.t0, ts < c.t0 + config.changeSeconds {
                let i = min(Int((ts - c.t0) * config.hz), c.trace.motion.count - 1)
                m = c.trace.motion[i]
            }
            return LaneChangeDetector.Sample(t: ts, rotationRate: m.rotationRate, gravity: m.gravity, speed: v)
        }
    }
}

extension SimulatedFix {
    /// The fix `meters` to the right of where it is (to the left when negative), as seen along its course: the car in a lane.
    public func shifted(right meters: Double) -> SimulatedFix {
        guard meters != 0 else { return self }
        var f = self
        f.point = RouteSimulator.move(point, bearing: course_deg + 90, meters: meters)
        return f
    }
}
