import MapLibre
import os
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// `-pinchbench 1` (LB-078): pinch zoom-out, z16 to z8, measured. Each pass jumps to z16 over a town, waits for the
/// map to settle, then zooms out and holds at z8 until every tile is in. A "pinch" pass feeds MapLibre's own pinch
/// handler four strokes of about two zoom levels each, every display frame, each ending with an outward fling, as a
/// thumb and finger would (gesture-in-progress mode and the fling animation included); a "jump" pass sets the zoom
/// once a frame without a gesture. `-pinchdelay <s>` waits that long after the first full render (default 5). It records render-frame gaps, main-thread hitches, how long parts of the screen showed only
/// the background (no land or water drawn), and tile parse times, and writes them to Documents/bench/pinch-*.json.
/// Pass 1 (Durham, cold) is the case Aditya saw; the other towns are cold too, and the last pass repeats Durham warm.
final class PinchBench {
    static let enabled = UserDefaults.standard.integer(forKey: "pinchbench") > 0
    static let signposter = OSSignposter(subsystem: "app.lowbridge", category: "PointsOfInterest")

    private struct Pass { let town: String, lat: Double, lon: Double, seconds: Double, pinch: Bool; var strokes = 4 }
    private static let passes = [
        Pass(town: "Durham", lat: 35.9940, lon: -78.8986, seconds: 2, pinch: true),
        Pass(town: "Charlotte", lat: 35.2271, lon: -80.8431, seconds: 2, pinch: true),
        Pass(town: "Greensboro", lat: 36.0726, lon: -79.7920, seconds: 1.5, pinch: false),
        Pass(town: "Asheville", lat: 35.5951, lon: -82.5515, seconds: 2, pinch: true),
        Pass(town: "Wilmington", lat: 34.2257, lon: -77.9447, seconds: 2, pinch: true),
        Pass(town: "Durham", lat: 35.9940, lon: -78.8986, seconds: 4, pinch: false),
        Pass(town: "Durham", lat: 35.9940, lon: -78.8986, seconds: 2, pinch: true),
        Pass(town: "Durham", lat: 35.9940, lon: -78.8986, seconds: 2.5, pinch: true, strokes: 5),  // on to about z6
        Pass(town: "Durham", lat: 35.9940, lon: -78.8986, seconds: 5.5, pinch: true, strokes: 11),  // WW-3: on to the whole globe (z0)
    ]
    static var delay: Double { UserDefaults.standard.object(forKey: "pinchdelay") == nil ? 5 : UserDefaults.standard.double(forKey: "pinchdelay") }
    private static let (fromZoom, toZoom) = (16.0, 8.0)

    private weak var map: MLNMapView?
    private let look: String
    private var link: CADisplayLink?
    private var index = 0
    private var phase = Phase.idle
    private enum Phase { case idle, settle, zoom, hold }
    private var phaseStart = 0.0, zoomEnd = 0.0, lastProbe = 0.0, idleAt: Double?
    private var frames: [Double] = [], ticks: [Double] = [], probes: [Probe.Sample] = [], probeCost: [Double] = []
    private var results: [[String: Any]] = []
    private var interval: OSSignpostIntervalState?
    private let fake = FakePinch()
    private var stroke = -1
    /// Tile parse start times and durations by zoom; MapLibre reports tile actions from its worker threads.
    private let tiles = OSAllocatedUnfairLock(initialState: (start: [String: Double](), parse: [Int: [Double]]()))

    init(map: MLNMapView, look: String) {
        self.map = map
        self.look = look
    }

    func start() {
        UIApplication.shared.isIdleTimerDisabled = true
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
        next()
    }

    private func next() {
        guard index < Self.passes.count, let map else { return finish() }
        let p = Self.passes[index]
        map.setCenter(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon), zoomLevel: Self.fromZoom, animated: false)
        phase = .settle; phaseStart = CACurrentMediaTime(); idleAt = nil
    }

    // MARK: events from the map view

    func frame(_ now: Double) { if phase == .zoom || phase == .hold { frames.append(now) } }

    func idle() { idleAt = CACurrentMediaTime() }

    func tile(_ op: MLNTileOperation, x: Int, y: Int, z: Int, overscaledZ: Int) {
        let key = "\(overscaledZ)/\(x)/\(y)", now = CACurrentMediaTime()
        tiles.withLock { s in
            switch op {
            case .startParse: s.start[key] = now
            case .endParse: if let t0 = s.start.removeValue(forKey: key) { s.parse[z, default: []].append((now - t0) * 1000) }
            default: break
            }
        }
    }

    // MARK: the scripted pinch

    @objc private func tick(_ l: CADisplayLink) {
        guard let map, let pass = index < Self.passes.count ? Self.passes[index] : nil else { return }
        let now = CACurrentMediaTime()
        switch phase {
        case .idle: return
        case .settle:  // wait until z16 is drawn (or 12 s), then start the pinch
            if let i = idleAt, i > phaseStart + 0.1, now - i > 0.5 || now - phaseStart > 12 { beginZoom() }
            else if now - phaseStart > 12 { beginZoom() }
        case .zoom where pass.pinch:
            ticks.append(now)
            pinch(map, now - phaseStart, now)
            probe(now)
        case .zoom:
            ticks.append(now)
            let f = min(1, (now - phaseStart) / pass.seconds)
            map.setCenter(map.centerCoordinate, zoomLevel: Self.fromZoom + (Self.toZoom - Self.fromZoom) * f, animated: false)
            probe(now)
            if f >= 1 { phase = .hold; zoomEnd = now; idleAt = nil }
        case .hold:  // until every tile at z8 is drawn and the map goes idle (or 10 s)
            ticks.append(now)
            probe(now)
            if let i = idleAt, i > zoomEnd { endPass(now, idle: i) } else if now - zoomEnd > 10 { endPass(now, idle: nil) }
        }
    }

    /// Four strokes (five: on to about z6) in 2 s: 0.35 s of pinching out 1.6 zoom levels, then lift with an outward fling (MapLibre eases
    /// on for 0.25 s), 0.15 s until the next stroke. Ends near z8.
    private func pinch(_ map: MLNMapView, _ t: Double, _ now: Double) {
        let period = 0.5, length = 0.35, strokes = Self.passes[index].strokes
        let sel = NSSelectorFromString("handlePinchGesture:")
        guard map.responds(to: sel) else { phase = .hold; zoomEnd = now; idleAt = nil; return }
        let k = Int(t / period), u = t - Double(k) * period
        fake.host = map
        fake.point = CGPoint(x: map.bounds.midX + 20, y: map.bounds.midY - 40)
        if k < strokes && k != stroke && u < length {
            stroke = k
            fake.state = .began; fake.scale = 1; fake.speed = 0
            map.perform(sel, with: fake)
        }
        if k == stroke && fake.state != .ended {
            if u < length {
                fake.state = .changed; fake.scale = pow(2, -1.6 * u / length)
                map.perform(sel, with: fake)
            } else {
                fake.state = .ended; fake.scale = pow(2, -1.6); fake.speed = -2
                map.perform(sel, with: fake)
            }
        }
        if k >= strokes && u > 0.3 { phase = .hold; zoomEnd = now; idleAt = nil }
    }

    private func beginZoom() {
        stroke = -1; fake.state = .possible
        frames = []; ticks = []; probes = []; probeCost = []
        tiles.withLock { $0 = ([:], [:]) }
        phase = .zoom; phaseStart = CACurrentMediaTime(); lastProbe = 0
        let town = Self.passes[index].town
        interval = Self.signposter.beginInterval("pinch", "\(town)")
    }

    /// At most every 50 ms; its cost is recorded (and is not inside any frame gap the map measures).
    private func probe(_ now: Double) {
        guard let map, now - lastProbe >= 0.05 else { return }
        lastProbe = now
        probes.append(Probe.sample(map, now))
        probeCost.append((CACurrentMediaTime() - now) * 1000)
    }

    private func endPass(_ now: Double, idle: Double?) {
        if let interval { Self.signposter.endInterval("pinch", interval) }
        let p = Self.passes[index]
        let start = phaseStart
        // Render-frame gaps while the camera moves; main-thread gaps (display link) through the hold as well.
        let zoomFrames = frames.filter { $0 <= zoomEnd + 0.05 }
        let gaps = zip(zoomFrames.dropFirst(), zoomFrames).map { ($0 - $1) * 1000 }
        let tickGaps = zip(ticks.dropFirst(), ticks).map { ($0 - $1) * 1000 }
        let parse = tiles.withLock { $0.parse }
        let r: [String: Any] = [
            "pass": index + 1, "town": p.town, "zoom_seconds": p.seconds, "mode": p.pinch ? "pinch" : "jump",
            "end_zoom": map?.zoomLevel ?? 0, "memory_mb": Self.footprintMB(), "cold": !results.contains { $0["town"] as? String == p.town },
            "frames": zoomFrames.count,
            "frame_ms_median": Self.pct(gaps, 0.5), "frame_ms_p95": Self.pct(gaps, 0.95), "frame_ms_max": gaps.max() ?? 0,
            "main_thread_gap_ms_max": tickGaps.max() ?? 0,
            "stalls_over_250ms": (gaps + tickGaps).filter { $0 > 250 }.count,
            "worst_stall_ms": max(gaps.max() ?? 0, tickGaps.max() ?? 0),
            "blank_any_ms_longest": Probe.longest(probes, \.blank, 1, now), "blank_all_ms_longest": Probe.longest(probes, \.blank, 9, now),
            "no_detail_any_ms_longest": Probe.longest(probes, \.noDetail, 1, now),
            "blank_probe_points": probes.reduce(0) { $0 + $1.blank }, "probes": probes.count,
            "blank_points_at_end": probes.last?.blank ?? 0, "no_detail_points_at_end": probes.last?.noDetail ?? 0,
            "probe_ms_median": Self.pct(probeCost, 0.5),
            "tiles_done_after_zoom_ms": idle.map { ($0 - zoomEnd) * 1000 } ?? -1,
            "zoom_window_ms": (zoomEnd - start) * 1000,
            "parse_ms_by_zoom": Dictionary(uniqueKeysWithValues: parse.map { ("z\($0.key)", ["n": $0.value.count, "median": Self.pct($0.value, 0.5), "max": $0.value.max() ?? 0]) }),
            "frame_gaps_ms": gaps.map { ($0 * 10).rounded() / 10 },
        ]
        results.append(r)
        print("PINCH pass \(index + 1) \(p.town) \(p.seconds)s: median \(Self.fmt(r["frame_ms_median"])) ms, worst \(Self.fmt(r["worst_stall_ms"])) ms, "
              + "blank any \(Self.fmt(r["blank_any_ms_longest"])) ms all \(Self.fmt(r["blank_all_ms_longest"])) ms, tiles done +\(Self.fmt(r["tiles_done_after_zoom_ms"])) ms, "
              + "end z\(String(format: "%.1f", map?.zoomLevel ?? 0)) blank points \(probes.last?.blank ?? 0)/9")
        index += 1
        phase = .idle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.next() }
    }

    private func finish() {
        link?.invalidate(); link = nil
        UIApplication.shared.isIdleTimerDisabled = false
        var u = utsname(); uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let out: [String: Any] = [
            "device": model, "ios": UIDevice.current.systemVersion, "look": look,
            "dark": map?.traitCollection.userInterfaceStyle == .dark, "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "thermal_state": ProcessInfo.processInfo.thermalState.rawValue, "fix": MapPerf.enabled,
            "from_zoom": Self.fromZoom, "to_zoom": Self.toZoom, "passes": results,
        ]
        let dir = URL.documentsDirectory.appending(path: "bench")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let file = dir.appending(path: "pinch-\(f.string(from: .now))-\(MapPerf.enabled ? "fix" : "nofix").json")
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: file) }
        print("PINCH done \(file.lastPathComponent)")
    }

    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    private static func pct(_ v: [Double], _ q: Double) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[min(s.count - 1, Int(Double(s.count - 1) * q + 0.5))]
    }
    private static func fmt(_ v: Any?) -> String { String(format: "%.0f", v as? Double ?? 0) }
}

/// LB-078 map performance settings; `-mapfix NO` turns them off to measure the before case in the same build.
enum MapPerf {
    static let enabled = UserDefaults.standard.object(forKey: "mapfix") == nil || UserDefaults.standard.bool(forKey: "mapfix")
}

/// A pinch recognizer the benchmark drives by hand and passes to MapLibre's pinch handler.
final class FakePinch: UIPinchGestureRecognizer {
    weak var host: UIView?
    var point = CGPoint.zero, speed: CGFloat = 0
    private var fakeState = UIGestureRecognizer.State.possible, fakeScale: CGFloat = 1
    override var state: UIGestureRecognizer.State { get { fakeState } set { fakeState = newValue } }
    override var scale: CGFloat { get { fakeScale } set { fakeScale = newValue } }
    override var velocity: CGFloat { speed }
    override var view: UIView? { host }
    override var numberOfTouches: Int { 2 }
    override func location(in view: UIView?) -> CGPoint { point }
    override func location(ofTouch i: Int, in view: UIView?) -> CGPoint { CGPoint(x: point.x, y: point.y + (i == 0 ? -60 : 60)) }
}

/// Nine points of the map: centre, four quarter points, and the middle of each edge (8% in), where the tiles of a
/// region end first when zooming out. `blank`: no land or water polygon is drawn there, so the
/// screen shows only the background color. `noDetail`: only the LB-078 underlay is drawn there (the real tile is
/// still loading); equal to `blank` without the underlay.
enum Probe {
    struct Sample { var t: Double, blank: Int, noDetail: Int }

    static func sample(_ map: MLNMapView, _ now: Double) -> Sample {
        let b = map.bounds
        let pts = [CGPoint(x: b.midX, y: b.midY)] + [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75),
                                                    (0.5, 0.08), (0.5, 0.92), (0.08, 0.5), (0.92, 0.5)]
            .map { CGPoint(x: b.width * $0.0, y: b.height * $0.1) }
        var s = Sample(t: now, blank: 0, noDetail: 0)
        for p in pts {
            let r = CGRect(origin: p, size: CGSize(width: 1, height: 1))
            let detail = !map.visibleFeatures(in: r, styleLayerIdentifiers: ["earth", "water"]).isEmpty
            let any = detail || !map.visibleFeatures(in: r, styleLayerIdentifiers: ["earth_low", "water_low"]).isEmpty
            if !detail { s.noDetail += 1 }
            if !any { s.blank += 1 }
        }
        return s
    }

    /// Longest run (ms) of samples with at least `min` points matching.
    static func longest(_ samples: [Sample], _ key: KeyPath<Sample, Int>, _ min: Int, _ end: Double) -> Double {
        var best = 0.0, start: Double?
        for s in samples {
            if s[keyPath: key] >= min { start = start ?? s.t } else if let r = start { best = max(best, s.t - r); start = nil }
        }
        if let r = start { best = max(best, end - r) }
        return best * 1000
    }
}

/// `-reloadbench 1` (LB-078): what the map shows after a style change or a memory warning, over Durham at z12 and z9.
/// Steps: the double appearance flip iOS makes when the app goes to the background, Dark and back, a switch to Depth,
/// Terrain and back, and a memory warning. For each: time until every tile is drawn again, and the longest stretch
/// where probe points show only the background (`blank`) or no real tile (`no_detail`). Writes Documents/bench/reload-*.json.
final class ReloadBench {
    static let enabled = UserDefaults.standard.integer(forKey: "reloadbench") > 0
    private weak var map: MLNMapView?
    private let restyle: (Look, Bool) -> Void
    private let look: Look, dark: Bool
    private var steps: [(String, () -> Void)] = []
    private var link: CADisplayLink?
    private var stepStart = 0.0, lastProbe = 0.0, idleAt: Double?, waiting = false
    private var samples: [Probe.Sample] = [], results: [[String: Any]] = []
    private var stepName = ""

    init(map: MLNMapView, look: Look, dark: Bool, restyle: @escaping (Look, Bool) -> Void) {
        self.map = map; self.look = look; self.dark = dark; self.restyle = restyle
    }

    func start() {
        UIApplication.shared.isIdleTimerDisabled = true
        let other: Look = look == .depth ? .classic : .depth
        for z in [12.0, 9.0] {
            // `-benchcenter lat,lon` moves it (e.g. off the tiles' edge, where the probe must report blank)
            let c = UserDefaults.standard.string(forKey: "benchcenter")?.split(separator: ",").compactMap { Double($0) } ?? [35.9940, -78.8986]
            steps.append(("goto z\(Int(z))", { [weak self] in
                self?.map?.setCenter(CLLocationCoordinate2D(latitude: c[0], longitude: c[1]), zoomLevel: z, animated: false)
            }))
            steps += [
                ("app to background (appearance flips twice)", { [self] in
                    restyle(look, !dark)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in restyle(look, dark) }
                }),
                (dark ? "to Light" : "to Dark", { [self] in restyle(look, !dark) }),
                (dark ? "back to Dark" : "back to Light", { [self] in restyle(look, dark) }),
                ("look \(other.rawValue)", { [self] in restyle(other, dark) }),
                ("look terrain", { [self] in restyle(.terrain, dark) }),
                ("look \(look.rawValue)", { [self] in restyle(look, dark) }),
                ("memory warning", { NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared) }),
            ]
        }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
        next()
    }

    func idle() { idleAt = CACurrentMediaTime() }

    private func next() {
        guard !steps.isEmpty else { return finish() }
        let (name, action) = steps.removeFirst()
        stepName = name; samples = []; idleAt = nil; waiting = true
        stepStart = CACurrentMediaTime(); lastProbe = 0
        action()
    }

    @objc private func tick() {
        guard waiting, let map else { return }
        let now = CACurrentMediaTime()
        if now - lastProbe >= 0.05 { lastProbe = now; samples.append(Probe.sample(map, now)) }
        // done once the map has gone idle after the step (the appearance flip needs its second change first), or 15 s
        let minWait = stepName.hasPrefix("app to background") ? 0.3 : 0.1
        guard let i = idleAt, i > stepStart + minWait || now - stepStart > 15 else { if now - stepStart > 15 { end(now, nil) }; return }
        end(now, i)
    }

    private func end(_ now: Double, _ idle: Double?) {
        waiting = false
        let r: [String: Any] = [
            "step": stepName, "zoom": map?.zoomLevel ?? 0,
            "tiles_done_ms": idle.map { ($0 - stepStart) * 1000 } ?? -1,
            "blank_any_ms_longest": Probe.longest(samples, \.blank, 1, now), "blank_all_ms_longest": Probe.longest(samples, \.blank, 9, now),
            "no_detail_any_ms_longest": Probe.longest(samples, \.noDetail, 1, now),
            "no_detail_all_ms_longest": Probe.longest(samples, \.noDetail, 9, now),
        ]
        if !stepName.hasPrefix("goto") { results.append(r) }
        print("RELOAD \(stepName): tiles done \(Int((r["tiles_done_ms"] as? Double) ?? 0)) ms, blank any \(Int(r["blank_any_ms_longest"] as! Double)) all \(Int(r["blank_all_ms_longest"] as! Double)) ms, no detail any \(Int(r["no_detail_any_ms_longest"] as! Double)) all \(Int(r["no_detail_all_ms_longest"] as! Double)) ms")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.next() }
    }

    private func finish() {
        link?.invalidate(); link = nil
        UIApplication.shared.isIdleTimerDisabled = false
        let out: [String: Any] = ["look": look.rawValue, "dark": dark, "fix": MapPerf.enabled, "ios": UIDevice.current.systemVersion, "steps": results]
        let dir = URL.documentsDirectory.appending(path: "bench")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let file = dir.appending(path: "reload-\(f.string(from: .now))-\(MapPerf.enabled ? "fix" : "nofix").json")
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: file) }
        print("RELOAD done \(file.lastPathComponent)")
    }
}
