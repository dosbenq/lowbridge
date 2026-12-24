import AVFoundation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import Observation

/// Speaks the prompts with AVSpeechSynthesizer: on-device voices only, so it works offline. The audio session ducks other
/// audio while a prompt plays and hands it back after. The mute switch is saved.
@MainActor @Observable
final class VoiceGuide: NSObject, AVSpeechSynthesizerDelegate {
    var muted = UserDefaults.standard.bool(forKey: "voiceMuted") {
        didSet { UserDefaults.standard.set(muted, forKey: "voiceMuted"); prompter.muted = muted; coach.muted = muted; if muted { silence() } }
    }
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var prompter = VoicePrompter()  // timing, wording, once-only and mute (LowbridgeGuidance)
    @ObservationIgnored private let t0 = Date()
    /// NAV-14 (US-26): volume, voice, mute on calls, alerts only and units; saved on every change (About > Voice).
    var settings = VoiceSettings.load() { didSet { settings.save(); applySettings(); if settings.voiceID != oldValue.voiceID { loadVoice() } } }
    /// The voice to speak with, looked up off the main thread (`loadVoice`); nil until then, which is the system's default voice.
    @ObservationIgnored private var voice: AVSpeechSynthesisVoice?

    override init() {
        super.init(); synth.delegate = self; prompter.muted = muted; coach.muted = muted; applySettings(); loadVoice()
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadVoice() }  // a voice was downloaded or deleted
        }
        NavAudio.shared.onStop = { [weak self] in self?.synth.stopSpeaking(at: .immediate) }  // NAV-9: a call or lost output cuts the prompt
    }

    /// Once per fix. A new route (a reroute) starts with nothing spoken.
    func guide(route: Int, maneuvers: [Maneuver], step: Int, toStep_m d: Double, speed_mps: Double?, at: GeoPoint, features: [RoadFeature]?, arrivalSide: StreetSide?) {
        prompter.metric = settings.metric(imperialCountry: RoadWarningSettings.imperial(RouteModel.shared.country))  // NAV-14: the units follow the setting
        guard let p = prompter.guide(route: route, maneuvers: maneuvers, step: step, toStep_m: d, speed_mps: speed_mps, at: at, features: features,
                                     arrivalSide: arrivalSide) else { return }
        speak(p.text, audible: p.audible, d: d)
    }

    /// "In a quarter mile, your destination will be on the right", once per route (GuidanceCues.swift). After `guide` on the same fix,
    /// so a turn prompt spoken now makes it wait.
    func arrivalAhead(route: Int, side: StreetSide?, toStep_m d: Double, legLength_m: Double, legSpeed: Double, speed_mps: Double, at: GeoPoint) {
        guard let p = arrivalCue.update(route: route, side: side, toStep_m: d, legLength_m: legLength_m, legSpeed: legSpeed, speed_mps: speed_mps, at: at,
                                        busy: synth.isSpeaking, muted: muted, alertsOnly: settings.alertsOnly,
                                        metric: settings.metric(imperialCountry: RoadWarningSettings.imperial(RouteModel.shared.country))) else { return }
        speak(p.text, audible: p.audible, d: d)
    }

    private func speak(_ text: String, audible: Bool, d: Double) {
        print(String(format: "VOICE t=%.1fs d=%.0f m muted=%d: %@", Date().timeIntervalSince(t0), d, audible ? 0 : 1, text))
        fflush(stdout)
        NavBackground.shared.notePrompt()
        guard audible else { return }
        let u = utterance(text)
        if synth.isSpeaking, Date() >= rerouteUntil { synth.stopSpeaking(at: .word) }  // a newer prompt replaces a stale one; "Rerouting" finishes first
        guard mayPlay else { return }  // a call or Siri has the audio
        NavAudio.shared.activate()
        synth.speak(u)
    }

    /// LB-065: the one-sentence read-back of a voice plan. Honors the mute like every prompt (and is printed either way, so a
    /// muted run shows what would have been said). Returns whether it was spoken.
    @discardableResult func readBack(_ text: String) -> Bool {
        print("VOICE_READBACK muted=\(muted ? 1 : 0): \(text)")
        fflush(stdout)
        NSLog("VOICE_READBACK muted=%d: %@", muted ? 1 : 0, text)
        guard !muted else { return false }
        let u = utterance(text)
        if synth.isSpeaking { synth.stopSpeaking(at: .word) }
        guard mayPlay else { return false }  // a call or Siri has the audio
        NavAudio.shared.activate()
        synth.speak(u)
        return true
    }

    /// Off-route detected (LB-036): cut any prompt being spoken and queue nothing more for the old route. Says "Rerouting" once
    /// (`RerouteCue`). Called on every fix until the new route lands, so the line itself is left alone while it is being said.
    func offRoute(route: Int, at: GeoPoint) {
        prompter.onOffRoute()
        if Date() >= rerouteUntil {
            synth.stopSpeaking(at: .immediate)
            end()
        }
        guard let p = rerouteCue.offRoute(route: route, at: at, now: Date().timeIntervalSinceReferenceDate, muted: muted, alertsOnly: settings.alertsOnly) else { return }
        speak(p.text, audible: p.audible, d: 0)
        if p.audible { rerouteUntil = Date().addingTimeInterval(Self.rerouteHold_s) }
    }

    func backOnRoute() { prompter.onBackOnRoute() }

    /// Cuts the prompt being spoken. What was already said stays said, so unmuting does not repeat it.
    private func silence() { synth.stopSpeaking(at: .immediate); end() }

    /// Free drive (LB-046): spoken alerts with no route, so no turn prompt to wait for. Same rules, mute and log line as `announce`.
    func announceFree(_ sel: RoadWarnings.Selection, speed_mps: Double, enabled: Bool, metric: Bool) {
        warner.enabled = enabled; warner.muted = muted
        guard let p = warner.update(sel, traveled_m: 0, toStep_m: .infinity, legSpeed: 0, speed_mps: speed_mps, busy: synth.isSpeaking, metric: metric) else { return }
        print(String(format: "VOICE_WARN t=%.1fs free muted=%d: %@", Date().timeIntervalSince(t0), p.audible ? 0 : 1, p.text))
        fflush(stdout)
        guard p.audible else { return }
        let u = utterance(p.text)
        guard mayPlay else { return }  // a call or Siri has the audio
        NavAudio.shared.activate()
        synth.speak(u)
    }

    /// Free drive ended: the next drive says each place again.
    func endFree() { warner.reset() }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        prompter.stop()
        warner.reset()  // LB-041: a new drive says each warning place again
        coach.reset()
        arrivalCue.reset(); rerouteCue.reset(); rerouteUntil = .distantPast
        end()
    }

    private func end() { NavAudio.shared.deactivate() }

    /// Asking the system for its voices can block for seconds (minutes were seen on a busy Mac's new simulator), so it is never done
    /// on the main thread and never per prompt.
    private func loadVoice() {
        let id = settings.voiceID
        Task.detached(priority: .userInitiated) { [weak self] in
            let v = VoiceCatalog.voice(id)
            await self?.use(v, chosen: id)
        }
    }
    private func use(_ v: AVSpeechSynthesisVoice?, chosen id: String?) { if settings.voiceID == id { voice = v } }

    // NAV-14 (US-26)
    private func applySettings() {
        prompter.alertsOnly = settings.alertsOnly
        coach.level = settings.level; coach.alertsOnly = settings.alertsOnly  // ND-1: Proficient leaves guidance exactly as it was
        warner.coaching = settings.level.coaches
    }
    private func utterance(_ text: String) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: text); u.voice = voice; u.volume = Float(settings.volume); return u
    }
    /// A call, Siri or an alarm has the audio: with "mute on calls" (the default) the prompt is dropped.
    private var mayPlay: Bool { !NavAudio.shared.micInUse && (!settings.muteOnCalls || NavAudio.shared.mayPlay()) }
    /// The sample sentence in Settings; honors the mute switch like every prompt. Returns whether it was spoken.
    @discardableResult func preview() -> Bool {
        guard !muted, !NavAudio.shared.micInUse else { return false }
        if synth.isSpeaking { synth.stopSpeaking(at: .immediate) }
        NavAudio.shared.activate()
        synth.speak(utterance("In half a mile, turn right onto Main Street."))
        return true
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in if !s.isSpeaking { end() } } }

    // MARK: road warnings (LB-041)
    // A separate path from the turn prompts: it never interrupts what is being spoken and holds while a turn prompt is near
    // (`RoadWarningAnnouncer`). A turn prompt that falls due while a warning plays replaces it, as any newer prompt does.
    @ObservationIgnored private var warner = RoadWarningAnnouncer()
    @ObservationIgnored private var lastTurnDue = Date.distantPast
    @ObservationIgnored private var arrivalCue = ArrivalAheadCue()
    @ObservationIgnored private var rerouteCue = RerouteCue()
    /// While "Rerouting" is being said, neither a later off-route fix nor the new route's first prompt cuts it (the prompt queues after it).
    @ObservationIgnored private var rerouteUntil = Date.distantPast
    private static let rerouteHold_s = 2.0
    /// ND-2: coaching cues for the New to US and Beginner levels. They use the same gaps as the road warnings, with more room before the next turn prompt.
    @ObservationIgnored private var coach = NewDriverCoach()

    /// Once per fix, before the turn prompt of the same fix. `route`...`instruction`: the upcoming maneuver, as given to `update`.
    func announce(_ sel: RoadWarnings.Selection, traveled_m t: Double, route: Int, step: Int, maneuvers: [Maneuver], features: [RoadFeature]?, toStep_m d: Double,
                  legSpeed: Double, speed_mps: Double, enabled: Bool, metric: Bool, coaching cs: NewDriverCoach.Step? = nil, warnings: [RoadWarning] = []) {
        // Is a turn prompt due on this fix (a copy of the turn prompter, so nothing is used up)? A new step's first prompt is
        // due at once, which the thresholds alone cannot tell. Then hold for `clearAfter_s`, even while muted.
        var peek = prompter
        if peek.guide(route: route, maneuvers: maneuvers, step: step, toStep_m: d, speed_mps: speed_mps, at: nil, features: features, arrivalSide: nil) != nil { lastTurnDue = Date() }
        let busy = synth.isSpeaking || Date().timeIntervalSince(lastTurnDue) < RoadWarningAnnouncer.clearAfter_s
        // The warnings and cues keep clear of the turn the voice is about to tell: past a silent "continue", as `guide` looks.
        let d = d + maneuvers[step..<VoicePrompt.spokenStep(maneuvers, from: step)].reduce(0) { $0 + $1.distance_m }
        warner.enabled = enabled; warner.muted = muted
        guard let p = warner.update(sel, traveled_m: t, toStep_m: d, legSpeed: legSpeed, speed_mps: speed_mps, busy: busy, metric: metric) else {
            if let cs, let c = coach.update(cs, warnings: warnings, traveled_m: t, toStep_m: d, legSpeed: legSpeed, speed_mps: speed_mps, busy: busy) {
                print(String(format: "VOICE_COACH t=%.1fs toStep=%.0f m muted=%d: %@", Date().timeIntervalSince(t0), d, c.audible ? 0 : 1, c.text))
                fflush(stdout)
                if c.audible, mayPlay { NavAudio.shared.activate(); synth.speak(utterance(c.text)) }
            }
            return
        }
        print(String(format: "VOICE_WARN t=%.1fs toStep=%.0f m muted=%d: %@", Date().timeIntervalSince(t0), d, p.audible ? 0 : 1, p.text))
        fflush(stdout)
        guard p.audible else { return }
        let u = utterance(p.text)
        guard mayPlay else { return }  // a call or Siri has the audio
        NavAudio.shared.activate()
        synth.speak(u)
    }
}
