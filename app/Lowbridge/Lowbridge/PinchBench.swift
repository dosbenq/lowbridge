import MapLibre
import os
import UIKit

/// `-pinchbench 1` (LB-078): scripted pinch zoom-out, z16 to z8, measured. Each pass jumps to z16 over a town, waits
/// for the map to settle, then drives the zoom down one display frame at a time (as a pinch does) and holds at z8 until
/// every tile is in. It records render-frame gaps, main-thread hitches, how long parts of the screen showed only
/// the background (no land or water drawn), and tile parse times, and writes them to Documents/bench/pinch-*.json.
/// Pass 1 (Durham, cold) is the case Aditya saw; the other towns are cold too, and the last pass repeats Durham warm.
final class PinchBench {
    static let enabled = UserDefaults.standard.integer(forKey: "pinchbench") > 0
    static let signposter = OSSignposter(subsystem: "app.lowbridge", category: "PointsOfInterest")

    private struct Pass { let town: String, lat: Double, lon: Double, seconds: Double }
    private static let passes = [
        Pass(town: "Durham", lat: 35.9940, lon: -78.8986, seconds: 1.5),
        Pass(town: "Charlotte", lat: 35.2271, lon: -80.8431, seconds: 1.5),
        Pass(town: "Greensboro", lat: 36.0726, lon: -79.7920, seconds: 1.5),
        Pass(town: "Asheville", lat: 35.5951, lon: -82.5515, seconds: 1.5),
        Pass(town: "Wilmington", lat: 34.2257, lon: -77.9447, seconds: 1.5),
        Pass(town: "Durham", lat: 35.9940, lon: -78.8986, seconds: 4),
        Pass(town: "Durham", lat: 35.9940, lon: -78.8986, seconds: 1.5),
    ]
    private static let (fromZoom, toZoom) = (16.0, 8.0)

    private weak var map: MLNMapView?
    private let look: String
    private var link: CADisplayLink?
    private var index = 0
    private var phase = Phase.idle
    private enum Phase { case idle, settle, zoom, hold }
    private var phaseStart = 0.0, zoomEnd = 0.0, lastProbe = 0.0, idleAt: Double?
    private var frames: [Double] = [], ticks: [Double] = [], probes: [(t: Double, blank: Int)] = [], probeCost: [Double] = []
    private var results: [[String: Any]] = []
    private var interval: OSSignpostIntervalState?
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

    private func beginZoom() {
        frames = []; ticks = []; probes = []; probeCost = []
        tiles.withLock { $0 = ([:], [:]) }
        phase = .zoom; phaseStart = CACurrentMediaTime(); lastProbe = 0
        let town = Self.passes[index].town
        interval = Self.signposter.beginInterval("pinch", "\(town)")
    }

    /// Five points (centre and four quarter points): a point is blank when no land or water polygon is drawn there,
    /// so the screen shows only the background color. At most every 50 ms; its cost is recorded and excluded.
    private func probe(_ now: Double) {
        guard let map, now - lastProbe >= 0.05 else { return }
        lastProbe = now
        let b = map.bounds
        let pts = [CGPoint(x: b.midX, y: b.midY)] + [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]
            .map { CGPoint(x: b.width * $0.0, y: b.height * $0.1) }
        let ids: Set<String> = ["earth", "water"]
        let blank = pts.filter { map.visibleFeatures(in: CGRect(origin: $0, size: CGSize(width: 1, height: 1)), styleLayerIdentifiers: ids).isEmpty }.count
        probes.append((now, blank))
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
        // Longest run with at least one blank probe point, and with all five blank.
        func longest(_ minBlank: Int) -> Double {
            var best = 0.0, runStart: Double?
            for s in probes {
                if s.blank >= minBlank { runStart = runStart ?? s.t } else if let r = runStart { best = max(best, s.t - r); runStart = nil }
            }
            if let r = runStart { best = max(best, now - r) }
            return best * 1000
        }
        let parse = tiles.withLock { $0.parse }
        let r: [String: Any] = [
            "pass": index + 1, "town": p.town, "zoom_seconds": p.seconds, "cold": !results.contains { $0["town"] as? String == p.town },
            "frames": zoomFrames.count,
            "frame_ms_median": Self.pct(gaps, 0.5), "frame_ms_p95": Self.pct(gaps, 0.95), "frame_ms_max": gaps.max() ?? 0,
            "main_thread_gap_ms_max": tickGaps.max() ?? 0,
            "stalls_over_250ms": (gaps + tickGaps).filter { $0 > 250 }.count,
            "worst_stall_ms": max(gaps.max() ?? 0, tickGaps.max() ?? 0),
            "blank_any_ms_longest": longest(1), "blank_all_ms_longest": longest(5),
            "blank_probe_points": probes.reduce(0) { $0 + $1.blank }, "probes": probes.count,
            "probe_ms_median": Self.pct(probeCost, 0.5),
            "tiles_done_after_zoom_ms": idle.map { ($0 - zoomEnd) * 1000 } ?? -1,
            "zoom_window_ms": (zoomEnd - start) * 1000,
            "parse_ms_by_zoom": Dictionary(uniqueKeysWithValues: parse.map { ("z\($0.key)", ["n": $0.value.count, "median": Self.pct($0.value, 0.5), "max": $0.value.max() ?? 0]) }),
            "frame_gaps_ms": gaps.map { ($0 * 10).rounded() / 10 },
        ]
        results.append(r)
        print("PINCH pass \(index + 1) \(p.town) \(p.seconds)s: median \(Self.fmt(r["frame_ms_median"])) ms, worst \(Self.fmt(r["worst_stall_ms"])) ms, "
              + "blank any \(Self.fmt(r["blank_any_ms_longest"])) ms all \(Self.fmt(r["blank_all_ms_longest"])) ms, tiles done +\(Self.fmt(r["tiles_done_after_zoom_ms"])) ms")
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
