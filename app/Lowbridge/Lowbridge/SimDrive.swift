import CoreLocation
import LowbridgeEngine
import LowbridgeGuidance
import Observation
import QuartzCore
import SwiftUI

/// In-app route simulator (LB-092): drives the planned route as a moving position, so guidance, voice, warnings and lanes
/// can be tested without driving or `simctl location`, on the simulator and on the iPhone.
///
/// A simulated source, not a mock of the pipeline: its fixes are full `CLLocation`s (course, speed, accuracy, a simulated
/// clock) handed to `RouteModel.fix`, the same entry real GPS fixes use (`MapView` `onLocation`), so the map matcher,
/// `RouteTracker`, off-route detection, voice, road warnings and the lane stage all run unchanged. While a simulated drive
/// is active the real fixes are dropped (`SimDrive.real`), so nothing real mixes in; a real drive never starts one.
///
/// Off by default and never remembered: the state lives in memory only, and only the launch argument `-simDrive 1` (read from
/// the process arguments, not from `UserDefaults`, which could hold an old value) or a tap in Settings > Advanced > Simulated drive starts it.
/// Launch arguments: `-simDrive 1` (starts as soon as a route exists), `-simSpeed 1|2|4|8`, `-simNoise 1` (GPS noise),
/// `-simMiss <n>` (go straight at maneuver n of the first route, to test rerouting), `-simLog <file>` (replay a motion log),
/// `-simLanes 0` (stay on the route line, no lanes), `-simMotion 0` (lane offsets in the fixes but no gyroscope), `-simLaneSeed <n>`.
///
/// Lanes (LB-091): the car drives in lanes where the route has a lane stretch (`SimulatedLaneDrive`): its fixes are offset
/// sideways to the lane it is in, and a synthetic gyroscope (`SyntheticMotion`) goes through a `LaneChangeDetector` here, as the
/// real one does in `LaneMotion`. The estimate is then made by the same `RouteModel` code as on a drive. The lane script is
/// the model's own (lane centres 3.6 m apart), so it shows the wiring and the best the estimator can do, not how a real road behaves.
@MainActor @Observable
final class SimDrive {
    static let shared = SimDrive()
    static let speeds = [1, 2, 4, 8]

    /// A simulated drive owns the location; real fixes are ignored. False after every launch.
    private(set) var active = false
    private(set) var running = false
    private(set) var multiplier = 1
    var noisy = false
    private(set) var note: String?
    /// The log being replayed instead of a route (`-simLog`); skip and miss do nothing then.
    private(set) var replaying = false

    private var sim: RouteSimulator?
    private var log: [SimulatedFix] = []
    private var logIndex = 0
    private var routeID = -1
    private var epoch = Date()
    private var ticker: Task<Void, Never>?
    private var pendingMiss: Int?
    // Lanes (LB-091): the script of the true lane, the detector on its synthetic motion, and what it costs.
    var lanesOn = true
    var motionOn = true
    private var laneSeed: UInt64 = 1
    private var lanes: SimulatedLaneDrive?
    private var last: SimulatedFix?  // where the drive ends
    private var detector = LaneChangeDetector()
    private var sampling = false
    private var laneCost = (samples: 0, sum: 0.0)
    /// Whether this simulated drive supplies lane-change motion (tells `RouteModel` that lane changes can be seen).
    var laneMotion: Bool { lanesOn && motionOn && !replaying }
    private var model: RouteModel { .shared }

    /// What `MapView` calls for a real fix: dropped while simulating.
    static func real(_ loc: CLLocation, into model: RouteModel) {
        guard !shared.active, !GPXDrive.shared.active else { return }
        model.fix(loc)
    }

    // MARK: launch

    private static func argument(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    private static func isOn(_ v: String?) -> Bool { ["1", "YES", "TRUE"].contains(v?.uppercased() ?? "") }

    /// Reads the launch arguments; with `-simDrive 1`, waits for a route and starts driving it.
    func launch() {
        guard Self.isOn(Self.argument("-simDrive")) else { return }
        if let s = Self.argument("-simSpeed").flatMap(Int.init), Self.speeds.contains(s) { multiplier = s }
        noisy = Self.isOn(Self.argument("-simNoise"))
        pendingMiss = Self.argument("-simMiss").flatMap(Int.init)
        lanesOn = Self.argument("-simLanes").map { Self.isOn($0) } ?? true
        motionOn = Self.argument("-simMotion").map { Self.isOn($0) } ?? true
        laneSeed = Self.argument("-simLaneSeed").flatMap(UInt64.init) ?? 1
        let file = Self.argument("-simLog")
        Task { [self] in
            for _ in 0..<1200 {  // up to 5 minutes for the engine and the first route
                if model.route != nil, !model.busy, !model.rerouting { return start(log: file) }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    // MARK: controls

    /// Drives the current route (or replays a motion log from `motion-logs/`). Starts navigation when it is not running yet.
    func start(log file: String? = nil) {
        guard !active else { return }
        if let file {
            guard let c = try? MotionLog.read(contentsOf: MotionRecorder.folder.appending(path: file)) else { note = "Cannot read \(file)"; return }
            log = RecordedFixes.fixes(c); logIndex = 0; replaying = true
            guard !log.isEmpty else { note = "No positions in \(file)"; return }
        } else {
            guard let r = model.route else { return }
            var s = RouteSimulator(route: r, line: model.line.map(GeoPoint.init), noise: noisy ? .gps : .none)
            if let m = pendingMiss { s.miss(maneuver: m) }
            sim = s; replaying = false
            makeLanes(for: r)
        }
        pendingMiss = nil
        if !model.navigating { model.startNavigation() }
        routeID = model.routeID; epoch = Date()
        active = true; running = true; note = nil
        model.setLaneMotionSeen(laneMotion)
        schedule()
    }

    func togglePause() { if active { running.toggle() } }

    func setMultiplier(_ m: Int) {
        guard Self.speeds.contains(m) else { return }
        multiplier = m
        if active { schedule() }
    }

    func cycleSpeed() { setMultiplier(Self.speeds[(Self.speeds.firstIndex(of: multiplier).map { $0 + 1 } ?? 0) % Self.speeds.count]) }

    /// Jumps to about 10 s before the upcoming maneuver (the next one, if that is close), as a burst of fixes.
    func skip() {
        guard active, !replaying, let burst = sim?.skipToNextManeuver() else { return }
        for (i, f) in burst.enumerated() { deliver(f, distance: (sim?.distance_m ?? 0) - 40 * Double(burst.count - 1 - i)) }  // fixes 40 m apart, the last at the car
    }

    /// The car goes straight on at the next turn, so the app has to reroute.
    func missNextTurn() {
        guard active, !replaying else { return }
        note = sim?.missNextTurn() == true ? "Will miss the next turn" : "No turn left to miss"
    }

    /// Ends the simulated drive and navigation with it: the next real fix must not reroute from the real position.
    func stop() {
        ticker?.cancel(); ticker = nil
        active = false; running = false; sim = nil; log = []; replaying = false; note = nil; lanes = nil; sampling = false
        model.setLaneMotionSeen(model.laneMotion.available)
        if model.navigating { model.stopNavigation() }
    }

    // MARK: ticking

    /// One fix per simulated second, delivered every 1/multiplier wall seconds.
    private func schedule() {
        ticker?.cancel()
        let period = Duration.milliseconds(1000 / multiplier)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: period)
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard active, running else { return }
        guard model.navigating else { return stop() }  // End on the route sheet, or a region reload
        if replaying {
            guard logIndex < log.count else { note = "Log ended"; running = false; return }
            deliver(log[logIndex]); logIndex += 1
            return
        }
        if model.routeID != routeID, let r = model.route {  // a reroute: the car carries on from where it is, on the new route
            routeID = model.routeID
            sim?.attach(route: r, line: model.line.map(GeoPoint.init))
            makeLanes(for: r)
        }
        guard let f = sim?.step() else {
            if let l = last { deliver(SimulatedFix(point: l.point, course_deg: l.course_deg, speed_mps: 0, accuracy_m: l.accuracy_m, t: l.t + 1)) }  // and it stops there
            note = "Arrived"; running = false; return
        }
        last = f
        deliver(f)
        if sim?.offRoute == true { note = model.rerouting ? "Missed the turn: rerouting" : "Missed the turn" } else if note?.hasPrefix("Missed") == true { note = nil }
    }

    private func makeLanes(for r: Route) {
        var c = SimulatedLaneDrive.Config(); c.seed = laneSeed; c.hz = 50  // the phone's rate here; LaneMotion samples at 25 Hz on a drive
        lanes = lanesOn ? SimulatedLaneDrive(route: r, config: c) : nil
        sampling = false; detector = LaneChangeDetector()
    }

    /// The fix as the lane script has the car: in its lane, with the synthetic gyroscope's samples since the last fix going
    /// through the detector first (the same order as a drive: motion arrives continuously, the fix once a second).
    private func inLane(_ f: SimulatedFix, distance: Double?) -> SimulatedFix {
        guard lanes != nil, let sim, !sim.offRoute else { return f }
        let wants = motionOn && model.laneWantsMotion
        if wants != sampling { sampling = wants; detector = LaneChangeDetector() }  // a fresh detector with each start of motion, as LaneMotion
        let out = lanes!.step(distance_m: distance ?? sim.distance_m, time_s: f.t, speed_mps: f.speed_mps, motion: wants)
        if !out.samples.isEmpty {
            let t0 = CACurrentMediaTime()
            for smp in out.samples { if let e = detector.push(smp) { model.laneChanged(e) } }
            laneCost.samples += out.samples.count; laneCost.sum += CACurrentMediaTime() - t0
            if laneCost.samples >= 500 {
                NSLog("LANE_SIM_COST %d samples avg %.1f us per sample (detector)", laneCost.samples, laneCost.sum / Double(laneCost.samples) * 1e6)
                laneCost = (0, 0)
            }
        }
        return f.shifted(right: out.lateral_m)
    }

    private func deliver(_ f0: SimulatedFix, distance: Double? = nil) {
        let f = replaying ? f0 : inLane(f0, distance: distance)
        model.fix(CLLocation(coordinate: .init(latitude: f.point.latitude, longitude: f.point.longitude), altitude: 0,
                             horizontalAccuracy: f.accuracy_m, verticalAccuracy: -1, course: f.course_deg, courseAccuracy: 5,
                             speed: f.speed_mps, speedAccuracy: 0.5, timestamp: epoch.addingTimeInterval(f.t)))
    }
}

/// The badge and the controls on the map while a simulated drive runs.
struct SimDriveOverlay: View {
    @State private var sim = SimDrive.shared

    var body: some View {
        if sim.active && !UITestHooks.hidesSimControls {
            VStack(alignment: .trailing, spacing: 8) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Simulated drive").font(Theme.Text.minimum.weight(.bold))
                    if let n = sim.note { Text(n).font(Theme.Text.minimum) }
                }
                .foregroundStyle(Theme.act.color)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.regularMaterial, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.act.color, lineWidth: 1.5))
                .accessibilityIdentifier("simBadge")
                button(sim.running ? "pause.fill" : "play.fill", sim.running ? "Pause" : "Play") { sim.togglePause() }
                Button { sim.cycleSpeed() } label: { Text("×\(sim.multiplier)").font(Theme.Text.cue.monospacedDigit()).frame(width: 44, height: 44) }
                    .background(.regularMaterial, in: .circle).accessibilityLabel("Speed").accessibilityIdentifier("simSpeed")
                button("forward.end.fill", "Skip to next maneuver") { sim.skip() }.disabled(sim.replaying)
                button("arrow.uturn.right", "Miss the next turn") { sim.missNextTurn() }.disabled(sim.replaying)
                button("xmark", "Stop simulated drive") { sim.stop() }
            }
            .padding(.trailing, 8)
        }
    }

    private func button(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(Theme.Text.cue).frame(width: 44, height: 44) }
            .background(.regularMaterial, in: .circle)
            .accessibilityLabel(label)
    }
}

/// Settings > Advanced: start a simulated drive on the planned route.
struct SimDriveSection: View {
    /// Closes Settings, so the drive is seen: this section is on a pushed page, where `dismiss` would only go back.
    var close: () -> Void
    @State private var sim = SimDrive.shared
    @State private var model = RouteModel.shared

    var body: some View {
        Section {
            Picker("Speed", selection: Binding(get: { sim.multiplier }, set: { sim.setMultiplier($0) })) {
                ForEach(SimDrive.speeds, id: \.self) { Text("×\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("GPS noise", isOn: $sim.noisy).disabled(sim.active)
            Toggle("Lanes and synthetic motion", isOn: $sim.lanesOn).disabled(sim.active)  // LB-091
            if sim.active {
                Button("Stop simulated drive", role: .destructive) { sim.stop() }
            } else {
                Button("Drive the planned route") { sim.start(); close() }.disabled(model.route == nil)
            }
        } header: { Text("Simulated drive") } footer: {
            Text("Moves a simulated position along the planned route through the same guidance as real GPS fixes, with the real location ignored meanwhile. Plan a route first. It is off every time the app starts.")
        }
    }
}
