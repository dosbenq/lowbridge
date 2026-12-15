import Foundation

/// Scoring of the lane-change detector against known lane changes (LB-070): synthetic drives here, and the marks a
/// passenger taps during a recorded ride (`MotionLog`).
public enum LaneChangeEvaluation {
    public struct Score: Sendable, Codable, Equatable {
        public var truths = 0, events = 0
        public var hits = 0           // events matching a truth in time and direction
        public var wrongDirection = 0 // events overlapping a truth with the other direction
        public var wrongLanes = 0     // hits with the wrong lane count
        public var seconds = 0.0

        public var misses: Int { truths - hits }
        public var falseAlarms: Int { events - hits }
        public var recall: Double { truths == 0 ? 1 : Double(hits) / Double(truths) }
        public var precision: Double { events == 0 ? 1 : Double(hits) / Double(events) }
        public var falseAlarmsPerHour: Double { seconds == 0 ? 0 : Double(falseAlarms) / seconds * 3600 }

        public static func + (a: Score, b: Score) -> Score {
            Score(truths: a.truths + b.truths, events: a.events + b.events, hits: a.hits + b.hits,
                  wrongDirection: a.wrongDirection + b.wrongDirection, wrongLanes: a.wrongLanes + b.wrongLanes,
                  seconds: a.seconds + b.seconds)
        }
    }

    /// Matches events to truths one to one: same direction and overlapping in time, with `slack` seconds either side.
    public static func score(events: [LaneChangeDetector.Event], truths: [SyntheticMotion.Truth], seconds: Double,
                             slack: Double = 1.5) -> Score {
        var s = Score(truths: truths.count, events: events.count, seconds: seconds)
        var used = Set<Int>()
        for e in events {
            let overlapping = truths.indices.filter { i in
                !used.contains(i) && e.start <= truths[i].end + slack && e.end >= truths[i].start - slack
            }
            if let i = overlapping.first(where: { truths[$0].direction == e.direction }) {
                used.insert(i); s.hits += 1
                if truths[i].lanes != e.lanes { s.wrongLanes += 1 }
            } else if !overlapping.isEmpty {
                s.wrongDirection += 1
            }
        }
        return s
    }

    /// Runs a detector over a synthetic trace.
    public static func run(_ trace: SyntheticMotion.Trace, config: LaneChangeDetector.Config = .init())
        -> (events: [LaneChangeDetector.Event], detector: LaneChangeDetector) {
        var d = LaneChangeDetector(config: config)
        var events: [LaneChangeDetector.Event] = []
        for s in trace.detectorSamples() { if let e = d.push(s) { events.append(e) } }
        return (events, d)
    }

    public enum Road: String, CaseIterable, Sendable, Codable { case freeway, city }

    /// A random drive of about `minutes`: straights, lane changes (single and double, left and right, 3 to 8 s on the
    /// freeway and 2.5 to 5 s in the city), road curves (some with a lane change inside), road S-bends with a large
    /// shift, and junction turns in the city. `negativesOnly` leaves the lane changes out.
    public static func randomDrive(road: Road, minutes: Double, seed: UInt64, negativesOnly: Bool = false)
        -> (maneuvers: [SyntheticMotion.Maneuver], speed: Double) {
        var rng = SyntheticMotion.Random(seed: seed)
        let speed = road == .freeway ? rng.uniform(25, 32) : rng.uniform(11, 18)
        var out: [SyntheticMotion.Maneuver] = [.straight(seconds: 8)]
        var t = 8.0
        while t < minutes * 60 {
            let straight = rng.uniform(6, 25)
            out.append(.straight(seconds: straight)); t += straight
            let dir: LaneChangeDetector.Direction = rng.uniform() < 0.5 ? .left : .right
            let lcSeconds = road == .freeway ? rng.uniform(3, 8) : rng.uniform(2.5, 5)
            let pick = rng.uniform()
            switch pick {
            case ..<0.45 where !negativesOnly:
                out.append(.laneChange(dir, seconds: lcSeconds)); t += lcSeconds
            case ..<0.52 where !negativesOnly:
                let s = lcSeconds * 1.6
                out.append(.laneChange(dir, seconds: s, lanes: 2)); t += s
            case ..<0.72:
                let radius = road == .freeway ? rng.uniform(400, 1500) : rng.uniform(80, 300)
                let deg = rng.uniform(10, 60) * (rng.uniform() < 0.5 ? 1 : -1)
                let hold = abs(deg) * .pi / 180 / (speed / radius) - 3
                let change: (LaneChangeDetector.Direction, Double)? =
                    !negativesOnly && hold > lcSeconds + 4 && rng.uniform() < 0.5 ? (dir, lcSeconds) : nil
                out.append(.curve(degrees: deg, radius: radius, laneChange: change))
                t += abs(deg) * .pi / 180 / (speed / radius) + 3
            case ..<0.86:
                let offset = rng.uniform(15, 40) * (rng.uniform() < 0.5 ? 1 : -1)
                let length = rng.uniform(250, 600)
                out.append(.sBend(offset: offset, length: length)); t += length / speed
            default:
                if road == .city {
                    let deg = (rng.uniform() < 0.5 ? 90.0 : -90.0) * rng.uniform(0.8, 1.1)
                    out.append(.turn(degrees: deg, seconds: rng.uniform(4, 7), speed: rng.uniform(5, 8))); t += 14
                } else {
                    let to = speed * rng.uniform(0.8, 1.1)
                    out.append(.speed(to: to, seconds: 10)); out.append(.speed(to: speed, seconds: 10)); t += 20
                }
            }
        }
        out.append(.straight(seconds: 8))
        return (out, speed)
    }

    public struct Row: Sendable, Codable {
        public var road: Road
        public var noise: String
        public var negativesOnly: Bool
        public var score: Score
        public var rejected: [String: Int]
    }

    /// The synthetic evaluation: `drives` random drives of `minutes` per road type and noise preset, seeded.
    /// `wanderHz` replaces the presets' lane-wander band (the driver's weaving), the least known part of the noise.
    public static func synthetic(drives: Int = 20, minutes: Double = 10, seed: UInt64 = 70,
                                 wanderHz: ClosedRange<Double>? = nil) -> [Row] {
        var presets: [(String, SyntheticMotion.Noise)] = [("ideal", .none), ("mounted", .mounted), ("loose", .loose),
                                                         ("handheld", .handheld)]
        if let wanderHz { for i in presets.indices { presets[i].1.laneWanderHz = wanderHz } }
        var rows: [Row] = []
        for negativesOnly in [false, true] {
            for road in Road.allCases {
                for (name, noise) in presets {
                    var total = Score()
                    var rejected: [String: Int] = [:]
                    for k in 0..<drives {
                        let s = seed &+ UInt64(k) &* 7919 &+ (road == .city ? 100_000 : 0) &+ (negativesOnly ? 1_000_000 : 0)
                        var rng = SyntheticMotion.Random(seed: s &+ 17)
                        let (maneuvers, speed) = randomDrive(road: road, minutes: minutes, seed: s, negativesOnly: negativesOnly)
                        let mount = SIMD3(rng.uniform(-0.6, 0.6), rng.uniform(-1.4, 0.2), rng.uniform(-.pi, .pi))
                        let trace = SyntheticMotion.make(maneuvers, speed: speed, noise: noise, mount: mount, seed: s &+ 3)
                        let (events, d) = run(trace)
                        total = total + score(events: events, truths: trace.truth, seconds: Double(trace.motion.count) / 50)
                        for (r, n) in d.rejected { rejected[r.rawValue, default: 0] += n }
                    }
                    rows.append(Row(road: road, noise: name, negativesOnly: negativesOnly, score: total, rejected: rejected))
                }
            }
        }
        return rows
    }
}
