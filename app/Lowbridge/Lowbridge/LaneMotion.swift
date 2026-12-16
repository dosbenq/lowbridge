import CoreMotion
import Foundation
import LowbridgeGuidance
import QuartzCore

/// The phone's gyroscope for lane changes while navigating (LB-091). Runs `LaneChangeDetector` (LB-070) on `CMDeviceMotion`
/// at `hz` and hands each lane change to `onChange` on the main actor. No permission prompt: device motion needs none.
///
/// Battery: `RouteModel` starts it only while a route is being followed, a lane stretch is near (`LaneFeed.wantsMotion`:
/// from 400 m before the estimator starts until the exit), no simulated drive runs and the record mode (which has its own
/// sampling) is off, and stops it everywhere else. 25 Hz, half of the record mode: the detector works from 20 Hz up
/// (docs/interfaces/lane_change.md, `testDetectsLaneChangesAt25Hz`), and the reference frame needs no magnetometer.
/// The detector runs on its own serial queue; nothing but a lane change reaches the main thread.
final class LaneMotion: @unchecked Sendable {
    static let hz = 25.0

    private let manager = CMMotionManager()
    private let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 1; q.name = "lane-motion"; q.qualityOfService = .userInitiated; return q }()
    private let lock = NSLock()
    private var speed: Double?                       // the latest GPS speed, written on main, read on the queue
    private var detector = LaneChangeDetector()      // touched only on `queue` while running
    private var t0 = 0.0
    private var cost = (n: 0, sum: 0.0, max: 0.0)    // seconds in `push`, on `queue`
    private(set) var running = false                // main only
    var onChange: (@MainActor (LaneChangeDetector.Event) -> Void)?

    var available: Bool { manager.isDeviceMotionAvailable }

    func setSpeed(_ v: Double?) { lock.lock(); speed = v.flatMap { $0 >= 0 ? $0 : nil }; lock.unlock() }

    @MainActor func start() {
        guard !running, manager.isDeviceMotionAvailable else { return }
        running = true
        queue.addOperation { [self] in detector = LaneChangeDetector(); t0 = ProcessInfo.processInfo.systemUptime; cost = (0, 0, 0) }
        manager.deviceMotionUpdateInterval = 1 / Self.hz
        manager.startDeviceMotionUpdates(to: queue) { @Sendable [weak self] m, _ in
            guard let self, let m else { return }
            self.handle(m)
        }
        NSLog("LANE_MOTION start %.0f Hz", Self.hz)
    }

    @MainActor func stop() {
        guard running else { return }
        running = false
        manager.stopDeviceMotionUpdates()
        NSLog("LANE_MOTION stop")
    }

    private func handle(_ m: CMDeviceMotion) {
        lock.lock(); let v = speed; lock.unlock()
        let r = SIMD3(m.rotationRate.x, m.rotationRate.y, m.rotationRate.z), g = SIMD3(m.gravity.x, m.gravity.y, m.gravity.z)
        let c0 = CACurrentMediaTime()
        let event = detector.push(.init(t: m.timestamp - t0, rotationRate: r, gravity: g, speed: v))
        let dt = CACurrentMediaTime() - c0
        cost.n += 1; cost.sum += dt; cost.max = max(cost.max, dt)
        if cost.n == 250 {  // every 10 s
            NSLog("LANE_MOTION_COST 250 samples avg %.1f us max %.1f us", cost.sum / 250 * 1e6, cost.max * 1e6)
            cost = (0, 0, 0)
        }
        if let event { Task { @MainActor in self.onChange?(event) } }
    }
}
