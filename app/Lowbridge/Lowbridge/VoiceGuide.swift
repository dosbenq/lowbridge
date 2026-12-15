import AVFoundation
import Foundation
import Observation

/// Speaks the prompts with AVSpeechSynthesizer: on-device voices only, so it works offline. The audio session ducks other
/// audio while a prompt plays and hands it back after. The mute switch is saved.
@MainActor @Observable
final class VoiceGuide: NSObject, AVSpeechSynthesizerDelegate {
    var muted = UserDefaults.standard.bool(forKey: "voiceMuted") {
        didSet { UserDefaults.standard.set(muted, forKey: "voiceMuted"); if muted { stop() } }
    }
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var route = -1                      // the route `spoken` belongs to
    @ObservationIgnored private var spoken: [Int: Set<Double>] = [:]  // thresholds used, by maneuver (the snap can step back across a corner)
    @ObservationIgnored private let t0 = Date()
    @ObservationIgnored private lazy var voice: AVSpeechSynthesisVoice? = AVSpeechSynthesisVoice.speechVoices()
        .filter { $0.language == "en-US" }.max { $0.quality.rawValue < $1.quality.rawValue }

    override init() { super.init(); synth.delegate = self }

    /// Once per fix. A new route (a reroute) starts with nothing spoken.
    func update(route: Int, step: Int, type: String, instruction: String, legSpeed: Double, toStep_m d: Double) {
        if self.route != route { self.route = route; spoken = [:] }
        let ts = VoicePrompt.thresholds(legSpeed: legSpeed)
        guard let t = VoicePrompt.due(thresholds: ts, spoken: &spoken[step, default: []], d: d) else { return }
        speak(VoicePrompt.text(instruction: instruction, type: type, threshold: t, last: t == ts.last, d: d), d: d)
    }

    func speak(_ text: String, d: Double) {
        print(String(format: "VOICE t=%.1fs d=%.0f m muted=%d: %@", Date().timeIntervalSince(t0), d, muted ? 1 : 0, text))
        fflush(stdout)
        guard !muted else { return }
        let u = AVSpeechUtterance(string: text)
        u.voice = voice
        if synth.isSpeaking { synth.stopSpeaking(at: .word) }  // a newer prompt replaces a stale one
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
        try? s.setActive(true)
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        route = -1
        end()
    }

    private func end() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in if !s.isSpeaking { end() } } }
}
