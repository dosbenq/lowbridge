import MapLibre
import UIKit

/// LB-074 measuring mode (`-landmarkBench YES`): flies scripted Overview, Cruise and lane-stage camera paths over Durham,
/// first without the landmark layer and then with it, and writes frame rate and memory per second to
/// Documents/lb074-bench.json (rewritten after every phase; `"finished": true` at the end). No routing, no voice.
final class LandmarkBench: NSObject {
    static var requested: Bool { UserDefaults.standard.bool(forKey: "landmarkBench") }
    static var output: URL { URL.documentsDirectory.appending(path: "lb074-bench.json") }
    /// The map asks for 60 fps (MapView sets preferredFramesPerSecond), so that is the target even on a 120 Hz screen.
    static var targetFPS: Int { min(UIScreen.main.maximumFramesPerSecond, 60) }

    struct Phase { var name: String, landmarks: Bool, stage: Landmarks.Stage, seconds: Double, path: Path }
    enum Path {
        case orbit(center: CLLocationCoordinate2D, zoom: Double, pitch: Double, fromHeading: Double, toHeading: Double)
        case drive(points: [CLLocationCoordinate2D], acrossDistance: Double, pitch: Double)
    }

    // Durham, NC. Cruise legs are about 800 m in 40 s (20 m/s, city arterial speed) past the models.
    static let chapelLeg: [CLLocationCoordinate2D] = [.init(latitude: 36.0003, longitude: -78.9478), .init(latitude: 36.0008, longitude: -78.9440),
                                                     .init(latitude: 36.0029, longitude: -78.9395)]
    static let ballparkLeg: [CLLocationCoordinate2D] = [.init(latitude: 35.9975, longitude: -78.9035), .init(latitude: 35.9945, longitude: -78.9032),
                                                        .init(latitude: 35.9905, longitude: -78.9045)]
    static let downtown = CLLocationCoordinate2D(latitude: 35.9975, longitude: -78.9230)

    static func phases(landmarks on: Bool) -> [Phase] {
        let tag = on ? "on" : "off"
        var p: [Phase] = [
            .init(name: "overview_\(tag)", landmarks: on, stage: .overview, seconds: 20,
                  path: .orbit(center: downtown, zoom: 14.2, pitch: 45, fromHeading: 300, toHeading: 390)),
            .init(name: "cruise_chapel_\(tag)", landmarks: on, stage: .cruise, seconds: 40, path: .drive(points: chapelLeg, acrossDistance: 700, pitch: 55)),
            .init(name: "cruise_ballpark_\(tag)", landmarks: on, stage: .cruise, seconds: 40, path: .drive(points: ballparkLeg, acrossDistance: 700, pitch: 55)),
        ]
        if on {  // the lane stage: low chase camera (zoom about 18.5), models loaded but hidden
            p.append(.init(name: "lane_stage", landmarks: true, stage: .lane, seconds: 12, path: .drive(points: ballparkLeg, acrossDistance: 160, pitch: 60)))
        }
        return p
    }

    private weak var map: MLNMapView?
    private let setLandmarks: (Bool, Landmarks.Stage) -> LandmarkLayer?
    private var link: CADisplayLink?
    private var phases: [Phase] = [], index = -1, phaseStart = 0.0, lastMove = -1.0
    private var report: [String: Any] = [:], done: [[String: Any]] = []
    private var samples: [[String: Any]] = []
    private var window = (start: 0.0, last: 0.0, ticks: 0, worst: 0.0, hitches: 0, mapFrames: 0)
    private var layer: LandmarkLayer?
    var mapFrames = 0  // bumped by the map delegate on every rendered frame

    init(map: MLNMapView, setLandmarks: @escaping (Bool, Landmarks.Stage) -> LandmarkLayer?) {
        self.map = map
        self.setLandmarks = setLandmarks
    }

    func start() {
        phases = Self.phases(landmarks: false) + Self.phases(landmarks: true)
        let d = UIDevice.current, scr = UIScreen.main
        report = ["story": "LB-074", "model": Self.machine(), "system": "\(d.systemName) \(d.systemVersion)",
                  "simulator": Self.simulator, "maxFPS": scr.maximumFramesPerSecond, "targetFPS": Self.targetFPS,
                  "screen": "\(Int(scr.nativeBounds.width))x\(Int(scr.nativeBounds.height))",
                  "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
                  "thermalStart": Self.thermal(), "look": UserDefaults.standard.string(forKey: "style") ?? "",
                  "startFootprintMB": Self.footprintMB(), "finished": false]
        print("LB074 bench start")
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: Float(scr.maximumFramesPerSecond), preferred: Float(scr.maximumFramesPerSecond))
        l.add(to: .main, forMode: .common)
        link = l
        next(CACurrentMediaTime())
    }

    private func next(_ now: Double) {
        if index >= 0 { finishPhase() }
        index += 1
        guard index < phases.count, let map else { return finish() }
        let p = phases[index]
        layer = setLandmarks(p.landmarks, p.stage)
        layer?.stage = p.stage
        phaseStart = now; lastMove = -1
        window = (now, now, 0, 0, 0, mapFrames)
        samples = []
        if case .drive(let pts, let across, let pitch) = p.path {  // jump to the start, then move once a second
            map.setCamera(MLNMapCamera(lookingAtCenter: pts[0], acrossDistance: across, pitch: pitch, heading: Self.bearing(pts[0], pts[1])), animated: false)
        }
        print("LB074 phase \(p.name)")
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        guard index < phases.count else { return }
        let p = phases[index], t = now - phaseStart
        let dt = now - window.last
        window.ticks += 1; window.worst = max(window.worst, dt)
        if dt > 1.5 / Double(Self.targetFPS) { window.hitches += 1 }
        window.last = now
        if now - window.start >= 1 { sample(now) }
        if t >= p.seconds { return next(now) }
        if lastMove < 0 || t - lastMove >= 1 { move(p, t); lastMove = t }
    }

    /// One camera update per second, animated linearly over the second, like guidance does with GPS fixes.
    private func move(_ p: Phase, _ t: Double) {
        guard let map else { return }
        let f = min((t + 1) / p.seconds, 1)
        switch p.path {
        case .orbit(let c, let z, let pitch, let h0, let h1):
            let cam = MLNMapCamera(lookingAtCenter: c, acrossDistance: Self.across(map, zoom: z, lat: c.latitude), pitch: pitch, heading: h0 + (h1 - h0) * f)
            map.setCamera(cam, withDuration: t == 0 ? 0 : 1, animationTimingFunction: CAMediaTimingFunction(name: .linear))
        case .drive(let pts, let across, let pitch):
            let (pos, heading) = Self.along(pts, f)
            map.setCamera(MLNMapCamera(lookingAtCenter: pos, acrossDistance: across, pitch: pitch, heading: heading),
                          withDuration: 1, animationTimingFunction: CAMediaTimingFunction(name: .linear))
        }
    }

    private func sample(_ now: Double) {
        let secs = now - window.start
        samples.append(["t": ((now - phaseStart) * 10).rounded() / 10,
                        "displayFps": ((Double(window.ticks) / secs) * 10).rounded() / 10,
                        "mapFps": ((Double(mapFrames - window.mapFrames) / secs) * 10).rounded() / 10,
                        "worstMs": (window.worst * 10000).rounded() / 10, "hitches": window.hitches,
                        "footprintMB": Self.footprintMB(), "availableMB": Self.availableMB(),
                        "zoom": ((map?.zoomLevel ?? 0) * 100).rounded() / 100,
                        "modelsDrawn": layer?.drawnLastFrame ?? 0])
        window = (now, now, 0, 0, 0, mapFrames)
    }

    private func finishPhase() {
        let p = phases[index]
        let fps = samples.compactMap { $0["displayFps"] as? Double }.sorted()
        let mapFps = samples.compactMap { $0["mapFps"] as? Double }.sorted()
        let foot = samples.compactMap { $0["footprintMB"] as? Double }
        let target = Double(Self.targetFPS)
        func q(_ a: [Double], _ p: Double) -> Double { a.isEmpty ? 0 : a[min(a.count - 1, Int(Double(a.count - 1) * p))] }
        var s: [String: Any] = ["name": p.name, "landmarks": p.landmarks, "stage": p.stage.rawValue, "seconds": p.seconds,
                                "medianFps": q(fps, 0.5), "p5Fps": q(fps, 0.05), "medianMapFps": q(mapFps, 0.5),
                                "windowsAtTarget": fps.isEmpty ? 0 : Double(fps.filter { $0 >= target * 0.95 }.count) / Double(fps.count),
                                "hitches": samples.reduce(0) { $0 + ($1["hitches"] as? Int ?? 0) },
                                "peakFootprintMB": foot.max() ?? 0, "endFootprintMB": foot.last ?? 0,
                                "maxModelsDrawn": samples.compactMap { $0["modelsDrawn"] as? Int }.max() ?? 0,
                                "thermalEnd": Self.thermal(), "samples": samples]
        if let layer, p.landmarks { s["triangles"] = layer.triangleCount; s["modelKB"] = layer.modelBytes / 1024 }
        done.append(s)
        print("LB074 \(p.name) median \(q(fps, 0.5)) fps, p5 \(q(fps, 0.05)), map \(q(mapFps, 0.5)), peak \(foot.max() ?? 0) MB, drawn \(s["maxModelsDrawn"]!)")
        write()
    }

    private func finish() {
        link?.invalidate(); link = nil
        func get(_ n: String) -> [String: Any]? { done.first { $0["name"] as? String == n } }
        var cmp: [[String: Any]] = []
        for path in ["overview", "cruise_chapel", "cruise_ballpark"] {
            guard let off = get("\(path)_off"), let on = get("\(path)_on") else { continue }
            let d = { (k: String) in ((on[k] as? Double ?? 0) - (off[k] as? Double ?? 0)) * 10 }
            cmp.append(["path": path, "medianFpsDelta": d("medianFps").rounded() / 10, "p5FpsDelta": d("p5Fps").rounded() / 10,
                        "peakFootprintDeltaMB": d("peakFootprintMB").rounded() / 10,
                        "windowsAtTargetOn": on["windowsAtTarget"] ?? 0])
        }
        report["comparison"] = cmp
        report["laneStageModelsDrawn"] = get("lane_stage")?["maxModelsDrawn"] ?? -1
        report["finished"] = true
        write()
        print("LB074 bench done \(cmp)")
    }

    private func write() {
        report["phases"] = done
        report["thermalNow"] = Self.thermal()
        if let d = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: Self.output, options: .atomic)
        }
    }

    /// Written when the bench cannot run (no map file): the device script stops waiting when it sees `error`.
    static func fail(_ why: String) {
        let r: [String: Any] = ["story": "LB-074", "error": why, "finished": true]
        if let d = try? JSONSerialization.data(withJSONObject: r, options: .prettyPrinted) { try? d.write(to: output) }
        print("LB074 bench error \(why)")
    }

    // MARK: helpers

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? (Double(info.phys_footprint) / 1_048_576 * 10).rounded() / 10 : -1
    }

    /// os_proc_available_memory: what the app may still allocate before jetsam. 0 in the simulator.
    static func availableMB() -> Double { (Double(os_proc_available_memory()) / 1_048_576 * 10).rounded() / 10 }

    static func thermal() -> String { ["nominal", "fair", "serious", "critical"][ProcessInfo.processInfo.thermalState.rawValue] }

    static var simulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    static func machine() -> String {
        if let m = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return m }
        var u = utsname(); uname(&u)
        return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dx = (b.longitude - a.longitude) * cos(a.latitude * .pi / 180), dy = b.latitude - a.latitude
        return (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Position and heading a fraction `f` of the way along the polyline.
    static func along(_ pts: [CLLocationCoordinate2D], _ f: Double) -> (CLLocationCoordinate2D, Double) {
        func len(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
            hypot((b.longitude - a.longitude) * cos(a.latitude * .pi / 180), b.latitude - a.latitude)
        }
        let segs = zip(pts, pts.dropFirst()).map { len($0, $1) }
        var rest = segs.reduce(0, +) * f
        for (i, s) in segs.enumerated() {
            if rest <= s || i == segs.count - 1 {
                let k = s > 0 ? min(rest / s, 1) : 0, a = pts[i], b = pts[i + 1]
                return (.init(latitude: a.latitude + (b.latitude - a.latitude) * k, longitude: a.longitude + (b.longitude - a.longitude) * k), bearing(a, b))
            }
            rest -= s
        }
        return (pts[0], 0)
    }

    /// Ground distance across the view at `zoom` (MapLibre zoom: a 512-point world at zoom 0).
    static func across(_ map: MLNMapView, zoom: Double, lat: Double) -> Double {
        2 * .pi * 6_378_137 * cos(lat * .pi / 180) / (512 * pow(2, zoom)) * Double(map.bounds.width)
    }
}
