import CoreLocation
import CoreMotion
import Foundation
import LowbridgeGuidance
import Observation
import UIKit

/// Record mode (LB-070): logs motion (CoreMotion, 50 Hz) and GPS fixes to a file on this device, for testing the lane-change
/// detector and the lane estimator on a real ride. Off unless the user starts it; files stay in Application Support (not the
/// Files app, left out of backups) and leave the device only if the user shares one. The detector runs live on the same
/// samples, so the screen can show what it found. Format: `docs/interfaces/lane_change.md`.
@MainActor @Observable
final class MotionRecorder: NSObject, CLLocationManagerDelegate {
    static let shared = MotionRecorder()
    static let hz = 50.0

    private(set) var recording = false
    private(set) var started: Date?
    private(set) var samples = 0
    private(set) var fixes = 0
    private(set) var bytes = 0
    private(set) var detected: [LaneChangeDetector.Event] = []
    private(set) var marks: [MotionLog.Mark] = []
    private(set) var logs: [URL] = []
    private(set) var error: String?
    /// Keep latitude and longitude in the log (needed to replay into the lane estimator). Off keeps only speed and course.
    var positions = UserDefaults.standard.object(forKey: "motionLogPositions") as? Bool ?? true {
        didSet { UserDefaults.standard.set(positions, forKey: "motionLogPositions") }
    }

    private let motion = CMMotionManager()
    private let location = CLLocationManager()
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.name = "motion-log"; return q }()
    // Touched only on `queue` while recording; not observed by SwiftUI.
    @ObservationIgnored private nonisolated(unsafe) var writer: MotionLog.Writer?
    @ObservationIgnored private nonisolated(unsafe) var detector = LaneChangeDetector()
    @ObservationIgnored private nonisolated(unsafe) var speed: Double?
    @ObservationIgnored private nonisolated(unsafe) var t0: TimeInterval = 0          // systemUptime at start: the log's clock
    @ObservationIgnored private nonisolated(unsafe) var lastFlush: TimeInterval = 0
    @ObservationIgnored private nonisolated(unsafe) var counts = (samples: 0, fixes: 0)

    static var folder: URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL.documentsDirectory
        return base.appending(path: "motion-logs", directoryHint: .isDirectory)
    }

    override private init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        location.activityType = .automotiveNavigation
        refreshLogs()
    }

    var available: Bool { motion.isDeviceMotionAvailable }

    func start() {
        guard !recording, motion.isDeviceMotionAvailable else {
            error = motion.isDeviceMotionAvailable ? nil : "Motion sensors are not available on this device."
            return
        }
        do {
            var folder = Self.folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            let now = Date()
            let name = "ride-" + now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
                .dateTimeSeparator(.standard).timeSeparator(.omitted)) + ".jsonl"
            let w = try MotionLog.Writer(url: folder.appending(path: name),
                                         header: .init(started: now, motionHz: Self.hz, positions: positions))
            let t0 = ProcessInfo.processInfo.systemUptime
            queue.addOperation { [self] in
                writer = w; detector = LaneChangeDetector(); speed = nil
                self.t0 = t0; lastFlush = t0; counts = (0, 0)
            }
            started = now
            samples = 0; fixes = 0; bytes = 0; detected = []; marks = []; error = nil
            recording = true
            UIApplication.shared.isIdleTimerDisabled = true  // recording stops if the phone locks
            location.requestWhenInUseAuthorization()
            location.startUpdatingLocation()
            motion.deviceMotionUpdateInterval = 1 / Self.hz
            motion.startDeviceMotionUpdates(using: .xArbitraryCorrectedZVertical, to: queue) { @Sendable [weak self] m, _ in
                guard let self, let m else { return }
                self.handle(m)
            }
            refreshLogs()
        } catch {
            self.error = "Could not start recording: \(error.localizedDescription)"
        }
    }

    func stop() {
        guard recording else { return }
        motion.stopDeviceMotionUpdates()
        location.stopUpdatingLocation()
        UIApplication.shared.isIdleTimerDisabled = false
        recording = false
        queue.addOperation { [self] in
            try? writer?.close()
            writer = nil
            Task { @MainActor in self.refreshLogs() }
        }
    }

    /// A lane change the user saw ("left" or "right"), or a note. Stored in the log as ground truth.
    func mark(_ label: String) {
        guard recording else { return }
        let t = ProcessInfo.processInfo.systemUptime
        queue.addOperation { [self] in
            let m = MotionLog.Mark(t: t - t0, label: label)
            writer?.append(.mark(m))
            Task { @MainActor in self.marks.append(m) }
        }
    }

    /// The app is going to the background: motion and location stop there, so say so in the log.
    func paused() {
        guard recording else { return }
        mark("paused")
        queue.addOperation { [self] in try? writer?.flush() }  // in case iOS ends the app while it is suspended
    }

    func delete(_ url: URL) {
        guard url.deletingLastPathComponent().standardizedFileURL == Self.folder.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: url)
        refreshLogs()
    }

    func deleteAll() {
        for url in logs where !(recording && url == logs.first) { try? FileManager.default.removeItem(at: url) }
        refreshLogs()
    }

    func refreshLogs() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        logs = urls.filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: On the recording queue

    private nonisolated func handle(_ m: CMDeviceMotion) {
        guard let writer else { return }
        let t = m.timestamp - t0
        let r = SIMD3(m.rotationRate.x, m.rotationRate.y, m.rotationRate.z)
        let g = SIMD3(m.gravity.x, m.gravity.y, m.gravity.z)
        let q = m.attitude.quaternion
        writer.append(.motion(.init(t: t, rotationRate: r, gravity: g,
                                    userAcceleration: SIMD3(m.userAcceleration.x, m.userAcceleration.y, m.userAcceleration.z),
                                    attitude: SIMD4(q.x, q.y, q.z, q.w))))
        counts.samples += 1
        let event = detector.push(.init(t: t, rotationRate: r, gravity: g, speed: speed))
        if m.timestamp - lastFlush >= 1 {
            lastFlush = m.timestamp
            try? writer.flush()
            let (n, f, b) = (counts.samples, counts.fixes, writer.bytes)
            Task { @MainActor in self.samples = n; self.fixes = f; self.bytes = b }
        }
        if let event { Task { @MainActor in self.detected.append(event); RouteModel.shared.laneChanged(event) } }  // LB-091: the lane feed uses these while recording
    }

    private nonisolated func record(_ l: CLLocation) {
        guard let writer else { return }
        // CLLocation.timestamp is wall-clock; put it on the log's clock (uptime since start).
        let t = ProcessInfo.processInfo.systemUptime - t0 - Date().timeIntervalSince(l.timestamp)
        let keep = writer.header.positions
        writer.append(.location(.init(t: t, latitude: keep ? l.coordinate.latitude : nil, longitude: keep ? l.coordinate.longitude : nil,
                                      accuracy: l.horizontalAccuracy, speed: l.speed, speedAccuracy: l.speedAccuracy,
                                      course: l.course, courseAccuracy: l.courseAccuracy)))
        if l.speed >= 0 { speed = l.speed }
        counts.fixes += 1
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        queue.addOperation { [self] in for l in locations { record(l) } }
    }
}
