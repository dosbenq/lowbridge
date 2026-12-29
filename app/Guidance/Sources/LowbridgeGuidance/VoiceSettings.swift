import Foundation

/// NAV-14 (US-26): the driver's voice choices. Plain values with a `UserDefaults` store, so `swift test` covers them;
/// the app's `VoiceGuide` applies them and About > Voice edits them.
public struct VoiceSettings: Equatable {
    public enum Units: String, CaseIterable, Equatable {
        case auto, miles, km
        public var title: String { switch self { case .auto: "Automatic"; case .miles: "Miles"; case .km: "Kilometers" } }
    }
    /// An utterance's own volume (0...1), which is relative to the phone's media volume: never louder than it.
    public static let volumeRange = 0.3...1.0
    public var volume = 1.0 { didSet { volume = min(max(volume, Self.volumeRange.lowerBound), Self.volumeRange.upperBound) } }
    /// An `AVSpeechSynthesisVoice` identifier; nil: the best installed English voice.
    public var voiceID: String?
    /// While a phone call is connected, prompts are not spoken (they still show on the card).
    public var muteOnCalls = true
    /// Only alerts (road warnings, speed cameras, arrival) are spoken; turn prompts are not.
    public var alertsOnly = false
    public var units = Units.auto
    /// ND-1: how much coaching the driver wants. Proficient (the default) leaves guidance exactly as it was.
    public var level = DriverLevel.proficient
    /// Fewer and shorter turn prompts at junctions the driver takes all the time (`KnownRoads`).
    public var shortOnKnownRoads = true
    public init() {}

    /// Never for a driver who is being coached: New to US driving and Beginner hear everything.
    public var shortensKnownRoads: Bool { shortOnKnownRoads && level == .proficient }

    /// Spoken distances in meters and kilometers? `.auto` follows the country of the roads (miles in the US).
    public func metric(imperialCountry: Bool) -> Bool {
        switch units { case .miles: false; case .km: true; case .auto: !imperialCountry }
    }

    public static let keys = (volume: "voiceVolume", voice: "voiceID", calls: "voiceMuteOnCalls", alertsOnly: "voiceAlertsOnly", units: "voiceUnits", level: "driverLevel", short: "voiceShortKnownRoads")

    public static func load(_ d: UserDefaults = .standard) -> VoiceSettings {
        var s = VoiceSettings()
        if d.object(forKey: keys.volume) != nil { s.volume = d.double(forKey: keys.volume) }
        s.voiceID = d.string(forKey: keys.voice)
        if d.object(forKey: keys.calls) != nil { s.muteOnCalls = d.bool(forKey: keys.calls) }
        s.alertsOnly = d.bool(forKey: keys.alertsOnly)
        s.units = d.string(forKey: keys.units).flatMap(Units.init) ?? .auto
        s.level = d.string(forKey: keys.level).flatMap(DriverLevel.init) ?? .proficient
        if d.object(forKey: keys.short) != nil { s.shortOnKnownRoads = d.bool(forKey: keys.short) }
        return s
    }

    public func save(_ d: UserDefaults = .standard) {
        d.set(volume, forKey: Self.keys.volume)
        if let voiceID { d.set(voiceID, forKey: Self.keys.voice) } else { d.removeObject(forKey: Self.keys.voice) }
        d.set(muteOnCalls, forKey: Self.keys.calls)
        d.set(alertsOnly, forKey: Self.keys.alertsOnly)
        d.set(units.rawValue, forKey: Self.keys.units)
        d.set(level.rawValue, forKey: Self.keys.level)
        d.set(shortOnKnownRoads, forKey: Self.keys.short)
    }
}

/// What the speaker button chooses. A coached driver can keep the sounds and cards without the voice.
public enum SoundMode: String, CaseIterable, Equatable {
    case voice, soundsOnly, off
    /// From the two saved switches. Proficient has no sounds, so muted is off.
    public init(muted: Bool, soundsOnly: Bool, level: DriverLevel) { self = !muted ? .voice : soundsOnly && level.coaches ? .soundsOnly : .off }
    public static func choices(_ level: DriverLevel) -> [SoundMode] { level.coaches ? allCases : [.voice, .off] }
    /// One tap further.
    public func next(_ level: DriverLevel) -> SoundMode {
        let all = Self.choices(level)
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }
    public func title(_ level: DriverLevel) -> String { switch self { case .voice: level.coaches ? "Voice and sounds" : "Voice on"; case .soundsOnly: "Sounds only"; case .off: "All sound off" } }
}

/// Spoken distances for drivers who want kilometers.
public enum MetricSpeech {
    /// "2 kilometers", "1.5 kilometers", "800 meters", "50 meters" (nearest 50 up to 500 m, nearest 100 above).
    public static func distance(_ m: Double) -> String {
        if m >= 950 {
            let n = (m / 1000 * 2).rounded() / 2
            if n == 1 { return "1 kilometer" }
            return n.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(n)) kilometers" : "\(n) kilometers"
        }
        let step = m > 500 ? 100.0 : 50.0
        return "\(max(Int((m / step).rounded() * step), 50)) meters"
    }
}

/// Which voices to list: English ones, best first, with a hint to download better.
public struct VoiceChoice: Equatable, Identifiable {
    public var id: String, name: String, language: String, quality: Int  // quality: 1 default, 2 enhanced, 3 premium
    public init(id: String, name: String, language: String, quality: Int) { self.id = id; self.name = name; self.language = language; self.quality = quality }
    public var qualityLabel: String { quality >= 3 ? "Premium" : quality == 2 ? "Enhanced" : "Standard" }

    public static func english(_ all: [VoiceChoice]) -> [VoiceChoice] {
        all.filter { $0.language.hasPrefix("en") }.sorted {
            let a = ($0.language == "en-US" ? 0 : 1, -$0.quality), b = ($1.language == "en-US" ? 0 : 1, -$1.quality)
            return a != b ? a < b : $0.name < $1.name
        }
    }
    /// Premium voices are a download in iOS Settings; the app cannot start it.
    public static let downloadHint = "Better voices are free in Settings > Accessibility > Spoken Content > Voices. Download an Enhanced or Premium one and it appears here."
}
