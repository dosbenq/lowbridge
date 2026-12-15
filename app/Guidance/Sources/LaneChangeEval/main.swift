import Foundation
import LowbridgeGuidance

// LB-070: lane-change detector evaluation.
//   lane-change-eval [--drives N] [--minutes M] [--seed S] [--wander-hz LO,HI] [--json OUT]
//                                                              synthetic drives, table per road type and phone placement
//   lane-change-eval --log RIDE.jsonl [--before S]             replay a recorded motion log; score against its left/right marks
//   lane-change-eval --write-sample OUT.jsonl                  a synthetic motion log (no positions) in the record-mode format
//   lane-change-eval --misses freeway|city [--noise ideal|mounted|handheld] [--drive K]   tuning: misses with nearby rejections

let args = Array(CommandLine.arguments.dropFirst())
func value(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func pct(_ x: Double) -> String { String(format: "%.0f%%", 100 * x) }

if let path = value("--log") {
    let log = try MotionLog.read(contentsOf: URL(fileURLWithPath: path))
    let before = Double(value("--before") ?? "") ?? 8
    var d = LaneChangeDetector()
    let events = log.detectorSamples().compactMap { d.push($0) }
    let truths = log.markedLaneChanges(before: before)
    print("log: \(String(format: "%.0f", log.duration)) s, \(log.motion.count) motion samples, \(log.locations.count) fixes, "
          + "\(log.marks.count) marks, \(log.damagedLines) damaged lines, positions \(log.header.positions ? "kept" : "left out")")
    for e in events {
        print(String(format: "  %7.1f-%7.1f s  %@ x%d  shift %5.1f m  peak %4.1f deg  confidence %.2f",
                     e.start, e.end, e.direction.rawValue, e.lanes, e.lateral, e.peakHeading * 180 / .pi, e.confidence))
    }
    for m in log.marks { print(String(format: "  mark %7.1f s  %@", m.t, m.label)) }
    print("rejected: \(d.rejected.map { "\($0.key.rawValue) \($0.value)" }.sorted().joined(separator: ", "))")
    if !truths.isEmpty {
        let s = LaneChangeEvaluation.score(events: events, truths: truths, seconds: log.duration)
        print("vs marks: recall \(pct(s.recall)), precision \(pct(s.precision)), \(s.falseAlarms) unmarked detections, "
              + "\(s.wrongDirection) wrong direction")
    }
} else if let road = value("--misses").flatMap(LaneChangeEvaluation.Road.init(rawValue:)) {
    // Debug: the lane changes missed on the first few drives of a road type, with the rejections near them.
    let noise: SyntheticMotion.Noise = value("--noise") == "handheld" ? .handheld : value("--noise") == "ideal" ? .none : .mounted
    for k in 0..<3 {
        let s = UInt64(70) &+ UInt64(k) &* 7919 &+ (road == .city ? 100_000 : 0)
        var rng = SyntheticMotion.Random(seed: s &+ 17)
        let (maneuvers, speed) = LaneChangeEvaluation.randomDrive(road: road, minutes: 6, seed: s)
        let mount = SIMD3(rng.uniform(-0.6, 0.6), rng.uniform(-1.4, 0.2), rng.uniform(-.pi, .pi))
        let trace = SyntheticMotion.make(maneuvers, speed: speed, noise: noise, mount: mount, seed: s &+ 3)
        let (events, d) = LaneChangeEvaluation.run(trace)
        print("drive \(k) speed \(String(format: "%.1f", speed))")
        for t in trace.truth where !events.contains(where: { $0.direction == t.direction && $0.start <= t.end + 1.5 && $0.end >= t.start - 1.5 }) {
            let near = d.recentRejections.filter { abs($0.start - t.start) < 15 }.map { "\($0.why.rawValue)@\(String(format: "%.1f", $0.start))" }
            print(String(format: "  missed %@ x%d %.1f-%.1f", t.direction.rawValue, t.lanes, t.start, t.end), near)
        }
    }
    var t = 0.0
    let dk = UInt64(value("--drive") ?? "") ?? 0
    let (maneuvers, speed) = LaneChangeEvaluation.randomDrive(road: road, minutes: 6, seed: 70 &+ dk &* 7919 &+ (road == .city ? 100_000 : 0))
    for m in maneuvers {
        let n = SyntheticMotion.make([m], speed: speed).motion.count
        print(String(format: "%7.1f", t), m); t += Double(n) / 50
    }
} else if let out = value("--write-sample") {
    let trace = SyntheticMotion.make([.straight(seconds: 10), .laneChange(.left, seconds: 5), .straight(seconds: 10),
                                      .curve(degrees: 25, radius: 600), .straight(seconds: 8), .laneChange(.right, seconds: 4),
                                      .straight(seconds: 10)],
                                     speed: 28, noise: .mounted, mount: SIMD3(0.2, -1.0, 0.4), seed: 70)
    let w = try MotionLog.Writer(url: URL(fileURLWithPath: out),
                                 header: .init(started: Date(timeIntervalSince1970: 1_800_000_000), motionHz: 50, positions: false,
                                               note: "synthetic: left change at 10 s, right change at 52 s"))
    var j = 0
    for m in trace.motion {
        while j < trace.speeds.count, trace.speeds[j].t <= m.t {
            w.append(.location(.init(t: trace.speeds[j].t, latitude: nil, longitude: nil, accuracy: 5, speed: trace.speeds[j].speed)))
            j += 1
        }
        w.append(.motion(.init(t: m.t, rotationRate: m.rotationRate, gravity: m.gravity)))
    }
    for t in trace.truth { w.append(.mark(.init(t: t.end + 1, label: t.direction.rawValue))) }
    try w.close()
    print("wrote \(out), \(w.bytes) bytes")
} else {
    let drives = Int(value("--drives") ?? "") ?? 20
    let minutes = Double(value("--minutes") ?? "") ?? 10
    let started = Date()
    let seed = UInt64(value("--seed") ?? "") ?? 70
    let wander = value("--wander-hz").map { $0.split(separator: ",").compactMap { Double($0) } }
    let rows = LaneChangeEvaluation.synthetic(drives: drives, minutes: minutes, seed: seed,
                                              wanderHz: wander.flatMap { $0.count == 2 ? $0[0]...$0[1] : nil })
    print("\(drives) drives x \(Int(minutes)) min per row, seed \(seed), lane wander \(wander.map { "\($0) Hz" } ?? "0.02-0.12 Hz"), "
          + "\(String(format: "%.1f", Date().timeIntervalSince(started))) s")
    print("| drives | road | phone | lane changes | detected | recall | precision | wrong direction | wrong lane count | false alarms per hour | rejected (top) |")
    print("|---|---|---|---|---|---|---|---|---|---|---|")
    for r in rows {
        let s = r.score
        let top = r.rejected.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        print("| \(r.negativesOnly ? "no lane changes" : "mixed") | \(r.road.rawValue) | \(r.noise) | \(s.truths) | \(s.hits) | "
              + "\(r.negativesOnly ? "-" : pct(s.recall)) | \(r.negativesOnly ? "-" : pct(s.precision)) | \(s.wrongDirection) | "
              + "\(s.wrongLanes) | \(String(format: "%.1f", s.falseAlarmsPerHour)) | \(top) |")
    }
    if let out = value("--json") {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(rows).write(to: URL(fileURLWithPath: out))
        print("wrote \(out)")
    }
}
