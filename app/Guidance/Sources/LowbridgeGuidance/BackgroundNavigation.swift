import Foundation

/// NAV-9: navigation that keeps going when the screen locks or another app is in front. Pure values, no CoreLocation or
/// AVFoundation, so `swift test` covers the decisions; the app's `NavBackground` applies them.

/// Whether and how location is kept running in the background.
public struct BackgroundLocationPolicy: Equatable, Sendable {
    public enum Authorization: Equatable, Sendable { case notDetermined, denied, whenInUse, always }

    /// What the location manager is set to. `pausesAutomatically` is always false: the system may pause updates when it
    /// thinks the car stopped, and a red light must not end guidance.
    public struct Config: Equatable, Sendable {
        public var allowsBackgroundUpdates: Bool
        public var pausesAutomatically = false
        public var showsBackgroundIndicator: Bool  // the blue bar/pill, so the driver sees the app is using location
        public var distanceFilter_m = 0.0          // every fix: matching and rerouting want each one
    }

    /// Guidance, or a free drive (road warnings), is running.
    public static func config(navigating: Bool, freeDrive: Bool, authorization a: Authorization) -> Config? {
        guard navigating || freeDrive else { return nil }  // nothing running: no location at all in the background
        guard a == .whenInUse || a == .always else { return nil }
        return Config(allowsBackgroundUpdates: true, showsBackgroundIndicator: true)
    }

    /// "Always" is not needed: When In Use plus the location background mode keeps updates coming after the app was
    /// in front when guidance started, and shows the blue indicator. Never ask for more than the feature needs.
    public static func shouldRequestAlways(_ a: Authorization) -> Bool { false }

    /// Whether the app has to ask for When In Use (the only request the app makes).
    public static func shouldRequestWhenInUse(_ a: Authorization) -> Bool { a == .notDetermined }
}

/// Drops a fix that was already given: while the app is in front the map's own location manager and the background one
/// both report, and the same position must not be matched twice (it would count twice toward off-route detection).
public struct FixDeduper: Sendable {
    public private(set) var lastTime: TimeInterval = -.infinity
    public private(set) var accepted = 0, dropped = 0
    public init() {}

    /// `time`: the fix's own timestamp (seconds since 1970). True when it is newer than the last one accepted.
    public mutating func accept(time: TimeInterval) -> Bool {
        guard time > lastTime + 0.05 else { dropped += 1; return false }  // fixes from two managers differ by milliseconds
        lastTime = time; accepted += 1
        return true
    }
    public mutating func reset() { self = FixDeduper() }
}

/// Is the app in front? `.active` only; inactive (a call banner, the app switcher) and background count as not in front, so the
/// background manager takes over from the map's.
public enum BackgroundFeedRule {
    public static func backgroundManagerFeeds(appActive: Bool, navigating: Bool, freeDrive: Bool) -> Bool {
        !appActive && (navigating || freeDrive)
    }
}

/// Spoken prompts around audio interruptions (a call, Siri, an alarm) and route changes (headphones out, Bluetooth gone).
public struct PromptInterruptGate: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        case interruptionBegan
        case interruptionEnded(shouldResume: Bool)
        case routeLost            // old device unavailable: headphones unplugged, car Bluetooth off
        case mediaServicesReset
    }
    public enum Action: Equatable, Sendable {
        case stopSpeaking          // cut what is playing; it is stale by the time the call ends
        case reactivateSession     // the next prompt reactivates it anyway; this is for a clean state
        case none
    }

    /// True while a call or Siri has the audio: prompts are dropped, not queued (a "turn left" after the turn is worse than silence).
    public private(set) var interrupted = false
    public private(set) var dropped = 0

    public init() {}

    public mutating func handle(_ e: Event) -> Action {
        switch e {
        case .interruptionBegan: interrupted = true; return .stopSpeaking
        case .interruptionEnded(let resume): interrupted = false; return resume ? .reactivateSession : .none
        case .routeLost: return .stopSpeaking
        case .mediaServicesReset: interrupted = false; return .reactivateSession
        }
    }

    /// Whether a prompt may be spoken now. Counts the ones dropped during an interruption.
    public mutating func mayPlay() -> Bool {
        if interrupted { dropped += 1; return false }
        return true
    }
}

/// What the audio session is set to for a prompt. Strings for the AVFoundation names, so the app and the tests share one
/// definition and a test can fail if the app drifts.
public enum PromptAudioSession {
    public static let category = "playback"       // plays with the screen locked (needs UIBackgroundModes audio) and over the silent switch
    public static let mode = "voicePrompt"        // the spoken-audio mode for turn-by-turn prompts
    public static let options: Set<String> = ["duckOthers", "interruptSpokenAudioAndMixWithOthers"]  // music is lowered, a podcast is paused and resumed
    public static let deactivateWith = "notifyOthersOnDeactivation"  // the other app resumes at full volume when the prompt ends
}

/// Measures that guidance keeps going while the app is not in front: fixes, reroutes and spoken-prompt calls with the time of each.
/// The app logs one `NAVBG` line per summary; the 20-minute locked drive reads them.
public struct BackgroundDriveLog: Sendable {
    public private(set) var fixes = 0, reroutes = 0, prompts = 0, backgroundFixes = 0
    public private(set) var longestGap_s = 0.0
    private var lastFix: TimeInterval?

    public init() {}

    public mutating func fix(at t: TimeInterval, inBackground: Bool) {
        if let l = lastFix { longestGap_s = max(longestGap_s, t - l) }
        lastFix = t; fixes += 1
        if inBackground { backgroundFixes += 1 }
    }
    public mutating func reroute() { reroutes += 1 }
    public mutating func prompt() { prompts += 1 }

    public var summary: String {
        String(format: "fixes=%d background=%d reroutes=%d prompts=%d longestGap=%.1fs", fixes, backgroundFixes, reroutes, prompts, longestGap_s)
    }
}
