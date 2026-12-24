import AVFoundation
import CoreLocation
import LowbridgeGuidance
import UIKit

/// NAV-9 (US-01): guidance that survives the screen locking or another app coming forward.
///
/// Location: this class owns a `CLLocationManager` that runs while guidance (or a free drive) runs, with background updates
/// allowed, no automatic pausing and the blue status indicator. MapLibre's own manager stops when the app is not in front,
/// so it cannot be the only fix source. While the app is in front both report; `FixDeduper` keeps one copy of each fix.
/// Permission stays When In Use (plus the Location Updates background mode); Always is never requested.
/// Settings come from `BackgroundLocationPolicy` (LowbridgeGuidance, unit tested).
@MainActor
final class NavBackground: NSObject, CLLocationManagerDelegate {
    static let shared = NavBackground()
    private let manager = CLLocationManager()
    private var dedupe = FixDeduper()
    private(set) var log = BackgroundDriveLog()
    private var running = false
    private var summaryTask: Task<Void, Never>?

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
    }

    private var authorization: BackgroundLocationPolicy.Authorization {
        switch manager.authorizationStatus {
        case .authorizedAlways: .always
        case .authorizedWhenInUse: .whenInUse
        case .denied, .restricted: .denied
        default: .notDetermined
        }
    }

    /// Called where guidance or free drive starts and stops.
    func sync(navigating: Bool, freeDrive: Bool) {
        let walking = WalkSession.shared.walking  // a walk needs the same: fixes and speech with the screen locked
        let navigating = navigating || walking
        manager.activityType = walking ? .fitness : .automotiveNavigation
        if BackgroundLocationPolicy.shouldRequestWhenInUse(authorization), navigating || freeDrive { manager.requestWhenInUseAuthorization() }
        guard let c = BackgroundLocationPolicy.config(navigating: navigating, freeDrive: freeDrive, authorization: authorization) else {
            if running { manager.stopUpdatingLocation(); manager.allowsBackgroundLocationUpdates = false; manager.showsBackgroundLocationIndicator = false; running = false
                NSLog("NAVBG off %@", log.summary); summaryTask?.cancel() }
            return
        }
        manager.allowsBackgroundLocationUpdates = c.allowsBackgroundUpdates
        manager.pausesLocationUpdatesAutomatically = c.pausesAutomatically
        manager.showsBackgroundLocationIndicator = c.showsBackgroundIndicator
        manager.distanceFilter = c.distanceFilter_m == 0 ? kCLDistanceFilterNone : c.distanceFilter_m
        guard !running else { return }
        running = true; dedupe.reset(); log = BackgroundDriveLog()
        manager.startUpdatingLocation()
        NSLog("NAVBG on auth=%@", String(describing: authorization))
        summaryTask = Task { [weak self] in  // one line a minute: the locked drive's evidence
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self else { return }
                NSLog("NAVBG %@ state=%d", log.summary, UIApplication.shared.applicationState.rawValue)
            }
        }
    }

    /// The one entry for fixes from either manager.
    func deliver(_ loc: CLLocation, into model: RouteModel) {
        guard dedupe.accept(time: loc.timestamp.timeIntervalSince1970) else { return }
        log.fix(at: loc.timestamp.timeIntervalSince1970, inBackground: UIApplication.shared.applicationState != .active)
        SimDrive.real(loc, into: model)
        WalkSession.shared.fix(loc)
    }

    func noteReroute() { log.reroute() }
    func notePrompt() { log.prompt() }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard running else { return }
            for l in locations where l.horizontalAccuracy >= 0 { deliver(l, into: .shared) }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) { NSLog("NAVBG location error: %@", error.localizedDescription) }
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        Task { @MainActor in sync(navigating: RouteModel.shared.navigating, freeDrive: RouteModel.shared.freeDrive) }
    }

    /// Keeps the process alive to finish a reroute that began just before the app left the front.
    func beginTask(_ name: String) -> UIBackgroundTaskIdentifier { UIApplication.shared.beginBackgroundTask(withName: name) }
    func endTask(_ id: UIBackgroundTaskIdentifier) { if id != .invalid { UIApplication.shared.endBackgroundTask(id) } }
}

/// The audio session for spoken prompts: playback (plays locked, needs the audio background mode), voice-prompt mode,
/// lowers music and pauses podcasts, handed back after. Interruptions (call, Siri, alarm) and a lost output (headphones
/// out) cut the prompt; the next prompt reactivates the session. `PromptInterruptGate` holds the rules.
@MainActor
final class NavAudio {
    static let shared = NavAudio()
    private var gate = PromptInterruptGate()
    var onStop: () -> Void = {}
    private(set) var configured = 0, activations = 0

    private init() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let opts = AVAudioSession.InterruptionOptions(rawValue: (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0)
            MainActor.assumeIsolated { self?.handle(type == .began ? .interruptionBegan : .interruptionEnded(shouldResume: opts.contains(.shouldResume))) }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let r = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            if r == .oldDeviceUnavailable { MainActor.assumeIsolated { self?.handle(.routeLost) } }
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handle(.mediaServicesReset) }
        }
    }

    private func handle(_ e: PromptInterruptGate.Event) {
        let a = gate.handle(e)
        NSLog("NAVAUDIO %@ -> %@", String(describing: e), String(describing: a))
        if a == .stopSpeaking { onStop() }
        if a == .reactivateSession { configure() }
    }

    /// False while a call or Siri has the audio: the prompt is dropped, not queued.
    func mayPlay() -> Bool { gate.mayPlay() }

    /// The microphone is open (voice trip planner): no prompt starts and the session stays as it is until it closes.
    private(set) var micInUse = false
    func holdForMic() { micInUse = true; onStop() }
    func releaseMic() { micInUse = false }

    func configure() {
        guard !micInUse else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        configured += 1
    }

    /// Before each spoken prompt.
    func activate() {
        guard !micInUse else { return }
        configure()
        try? AVAudioSession.sharedInstance().setActive(true)
        activations += 1
    }

    func deactivate() { guard !micInUse else { return }; try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
}
