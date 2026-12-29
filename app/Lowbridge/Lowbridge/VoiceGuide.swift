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
        didSet { UserDefaults.standard.set(muted, forKey: "voiceMuted"); prompter.muted = muted; if muted { silence() } }
    }
    /// With the voice muted, a coached driver still hears the four sounds (the speaker button's second state).
    private var soundsOnly = UserDefaults.standard.bool(forKey: "voiceSoundsOnly") { didSet { UserDefaults.standard.set(soundsOnly, forKey: "voiceSoundsOnly") } }
    var mode: SoundMode {
        get { SoundMode(muted: muted, soundsOnly: soundsOnly, level: settings.level) }
        set { soundsOnly = newValue == .soundsOnly; muted = newValue != .voice; if newValue == .off { player.silence(); end() } }
    }
    /// The sounds, the picture card and the edge light of a coached driver.
    let player = CoachPlayer()
    @ObservationIgnored private let synth = AVSpeechSynthesizer()
    @ObservationIgnored private var prompter = VoicePrompter()  // timing, wording, once-only and mute (LowbridgeGuidance)
    @ObservationIgnored private let t0 = Date()
    /// NAV-14 (US-26): volume, voice, mute on calls, alerts only and units; saved on every change (Settings > Voice).
    var settings = VoiceSettings.load() { didSet { settings.save(); applySettings(); if settings.voiceID != oldValue.voiceID { loadVoice() } } }
    /// The voice to speak with, looked up off the main thread (`loadVoice`); nil until then, which is the system's default voice.
    @ObservationIgnored private var voice: AVSpeechSynthesisVoice?

    override init() {
        super.init(); synth.delegate = self; prompter.muted = muted; applySettings(); loadVoice()
        player.onEnd = { [weak self] in if self?.synth.isSpeaking == false { self?.end() } }
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadVoice() }  // a voice was downloaded or deleted
        }
        NavAudio.shared.onStop = { [weak self] in self?.synth.stopSpeaking(at: .immediate); self?.player.silence() }  // NAV-9: a call or lost output cuts the prompt
    }

    /// What the coaching of a fix needs besides the turn. `moments` is asked for once per route.
    struct CoachFix { var traveled_m: Double, speed_mps: Double, offset_m: Double, lanesToMove: Int?, moments: () -> [DriveMoment] }

    /// Once per fix. A new route (a reroute) starts with nothing spoken. `coaching`: at a coached level, where the car is; the coach then
    /// decides when the turn prompt is said, so that the two never talk over each other.
    func guide(route: Int, maneuvers: [Maneuver], step: Int, toStep_m d: Double, speed_mps: Double?, at: GeoPoint, features: [RoadFeature]?, arrivalSide: StreetSide?,
               endIsDestination: Bool = true, coaching: CoachFix? = nil, avoid: Set<String> = [], start: String? = nil, known: Set<Int> = []) {
        prompter.metric = settings.metric(imperialCountry: RoadWarningSettings.imperial(RouteModel.shared.country))  // NAV-14: the units follow the setting
        let plan = prompter.guide(route: route, maneuvers: maneuvers, step: step, toStep_m: d, speed_mps: speed_mps, at: at, features: features, arrivalSide: arrivalSide,
                                  endIsDestination: endIsDestination, avoid: avoid, start: start, known: known)
        knownTurns = (route, known)
        atKnownTurn = known.contains(VoicePrompt.spokenStep(maneuvers, from: step))
        guard let c = coaching else { if let p = plan { speak(p.text, audible: p.audible, d: d) }; return }
        let now = Date().timeIntervalSinceReferenceDate, said = VoicePrompt.spokenStep(maneuvers, from: step)
        coach.metric = prompter.metric
        coach.follow(route: route, now: now, moments: c.moments())
        let out = coach.update(traveled_m: c.traveled_m, speed_mps: c.speed_mps, now: now, speaking: synth.isSpeaking || player.sounding, plan: plan, planStep: said,
                               arrival: maneuvers[said].type.hasPrefix("arrive"), step: step, offset_m: c.offset_m, lanesToMove: c.lanesToMove)
        coachRoom_s = coach.roomBefore(traveled_m: c.traveled_m, speed_mps: c.speed_mps)
        player.show(coach)
        if let p = out.plan { speak(p.text, audible: p.audible, d: d) }
        if let q = out.cue { cue(q) }
    }

    /// Asked for with a tap on the header. Not while muted: the speaker button has the last word.
    func sayAgain(maneuvers: [Maneuver], step: Int, toStep_m d: Double, endIsDestination: Bool, avoid: Set<String> = []) {
        let metric = settings.metric(imperialCountry: RoadWarningSettings.imperial(RouteModel.shared.country))
        guard let text = VoicePrompt.again(maneuvers, step: step, toStep_m: d, metric: metric, endIsDestination: endIsDestination, avoid: avoid) else { return }
        speak(text, audible: !muted, d: d)
    }

    /// The sound first, then the words; the card and the screen edge follow the words. Drawn even when nothing may be heard.
    private func cue(_ c: MomentCoach.Cue) {
        let hear = mode != .off && mayPlay, line = muted ? nil : c.line
        print(String(format: "VOICE_COACH t=%.1fs d=%.0f m sound=%@ muted=%d %@: %@", Date().timeIntervalSince(t0), c.d_m, c.sound?.rawValue ?? "-", muted ? 1 : 0, c.beat.rawValue, c.line ?? ""))
        fflush(stdout)
        NavBackground.shared.notePrompt()
        if hear { NavAudio.shared.activate() }
        player.begin(c, audible: hear, spoken: hear && line != nil)
        guard hear, let line else { return }
        let u = utterance(line)
        u.preUtteranceDelay = c.sound == nil ? 0 : CoachPlayer.wordsAfter_s
        cueUtterance = u
        synth.speak(u)
    }

    /// Settings: one of the four sounds, to learn it.
    func sample(_ s: CoachSound) {
        guard !NavAudio.shared.micInUse else { return }
        NavAudio.shared.activate(); player.play(s)
    }

    /// "In a quarter mile, your destination will be on the right", once per route (GuidanceCues.swift). After `guide` on the same fix,
    /// so a turn prompt spoken now makes it wait.
    func arrivalAhead(route: Int, side: StreetSide?, toStep_m d: Double, legLength_m: Double, legSpeed: Double, speed_mps: Double, at: GeoPoint) {
        guard let p = arrivalCue.update(route: route, side: side, toStep_m: d, legLength_m: legLength_m, legSpeed: legSpeed, speed_mps: speed_mps, at: at,
                                        busy: synth.isSpeaking || coachRoom_s < 5, muted: muted, alertsOnly: settings.alertsOnly,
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
    var speaking: Bool { synth.isSpeaking || player.sounding }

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
    /// (`RerouteCue`), and to a Beginner that it is okay to have missed a turn. Called on every fix until the new route lands, so the line itself is left alone while it is being said.
    /// A question, not an instruction: held while anything else is being said or a turn prompt is near. False: try again shortly.
    func ask(_ text: String, room_s: Double = 6) -> Bool {
        if muted { return true }
        guard !synth.isSpeaking, !player.sounding, coachRoom_s >= room_s, Date().timeIntervalSince(lastTurnDue) >= RoadWarningAnnouncer.clearAfter_s else { return false }
        return readBack(text)
    }

    func offRoute(route: Int, at: GeoPoint) {
        prompter.onOffRoute()
        if Date() >= rerouteUntil {
            synth.stopSpeaking(at: .immediate)
            end()
        }
        let now = Date().timeIntervalSinceReferenceDate, calm = settings.level == .beginner
        let p = rerouteCue.offRoute(route: route, at: at, now: now, muted: muted, alertsOnly: settings.alertsOnly, line: calm ? CoachScript.missed : RerouteCue.line)
        if settings.level.coaches { coach.offRoute(missed: p != nil, now: now); player.show(coach) }
        guard let p else { return }
        speak(p.text, audible: p.audible, d: 0)
        if p.audible { rerouteUntil = Date().addingTimeInterval(calm ? Self.calmHold_s : Self.rerouteHold_s) }
    }

    /// Beside the route with no road to start a new one on (a car park): the coach's card is about a turn the car is not driving to.
    func besideRoute() { coach.offRoute(missed: false, now: Date().timeIntervalSinceReferenceDate); player.show(coach) }

    func backOnRoute() { prompter.onBackOnRoute(); coach.backOnRoute() }

    /// Cuts the prompt being spoken. What was already said stays said, so unmuting does not repeat it.
    private func silence() { synth.stopSpeaking(at: .immediate); end() }

    /// Free drive (LB-046): spoken alerts with no route, so no turn prompt to wait for. Same rules, mute and log line as `announce`.
    func announceFree(_ sel: RoadWarnings.Selection, speed_mps: Double, measured_mps: Double?, enabled: Bool, metric: Bool) {
        warner.enabled = enabled; warner.muted = muted; warner.coached = []  // the coach needs a route
        guard let p = warner.update(sel, traveled_m: 0, toStep_m: .infinity, legSpeed: 0, speed_mps: speed_mps, busy: synth.isSpeaking, metric: metric,
                                    measured_mps: measured_mps, margin: SpeedBadge.margin) else { return }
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
        laneVoice = LaneCueVoice()
        coach.reset(); player.reset(); coachRoom_s = .infinity
        arrivalCue.reset(); rerouteCue.reset(); rerouteUntil = .distantPast
        end()
    }

    private func end() { if !player.sounding { NavAudio.shared.deactivate() } }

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
        player.volume = Float(settings.volume)
        if settings.level.coaches { player.prepare() } else { player.reset() }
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
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, willSpeakRangeOfSpeechString r: NSRange, utterance u: AVSpeechUtterance) {
        Task { @MainActor in if u === cueUtterance { player.spoke(r.location) } }  // the check being named is lit
    }

    // MARK: lane cues

    /// Once per fix, after the turn prompt: the lane line's words where no turn prompt names the lane (a lane to get out of, or the
    /// side to turn from without painted lanes). Waits for anything being said, and is not said at all with alerts only.
    func sayLane(_ cue: LaneCue?, route: Int, toStep_m d: Double) {
        let busy = synth.isSpeaking || player.sounding || coachRoom_s < 4 || Date().timeIntervalSince(lastTurnDue) < RoadWarningAnnouncer.clearAfter_s
        if atKnownTurn && cue?.warns != true { return }  // the driver knows the lane for this turn; a lane to get out of is still said
        guard !muted, !settings.alertsOnly, let text = laneVoice.due(cue, route: route, busy: busy) else { return }
        speak(text, audible: true, d: d)
    }
    @ObservationIgnored private var laneVoice = LaneCueVoice()
    /// The turns of the route that the driver takes all the time, as `guide` was last given them.
    @ObservationIgnored private var knownTurns: (route: Int, turns: Set<Int>) = (-1, [])
    @ObservationIgnored private var atKnownTurn = false

    // MARK: road warnings (LB-041)
    // A separate path from the turn prompts: it never interrupts what is being spoken and holds while a turn prompt is near
    // (`RoadWarningAnnouncer`). A turn prompt that falls due while a warning plays replaces it, as any newer prompt does.
    @ObservationIgnored private var warner = RoadWarningAnnouncer()
    @ObservationIgnored private var lastTurnDue = Date.distantPast
    @ObservationIgnored private var arrivalCue = ArrivalAheadCue()
    @ObservationIgnored private var rerouteCue = RerouteCue()
    /// While "Rerouting" is being said, neither a later off-route fix nor the new route's first prompt cuts it (the prompt queues after it).
    @ObservationIgnored private var rerouteUntil = Date.distantPast
    private static let rerouteHold_s = 2.0, calmHold_s = 4.5
    /// ND-2: what New to US and Beginner drivers hear at the hard moments of a route (LowbridgeGuidance).
    @ObservationIgnored private var coach = MomentCoach()
    @ObservationIgnored private var cueUtterance: AVSpeechUtterance?
    /// Seconds until the coach's next line: other alerts stay out of its way.
    @ObservationIgnored private var coachRoom_s = Double.infinity

    /// Once per fix, before the turn prompt of the same fix. `route`...`instruction`: the upcoming maneuver, as given to `update`.
    func announce(_ sel: RoadWarnings.Selection, traveled_m t: Double, route: Int, step: Int, maneuvers: [Maneuver], features: [RoadFeature]?, toStep_m d: Double,
                  legSpeed: Double, speed_mps: Double, enabled: Bool, metric: Bool, measured_mps: Double?) {
        // Is a turn prompt due on this fix (a copy of the turn prompter, so nothing is used up)? A new step's first prompt is
        // due at once, which the thresholds alone cannot tell. Then hold for `clearAfter_s`, even while muted.
        var peek = prompter
        if peek.guide(route: route, maneuvers: maneuvers, step: step, toStep_m: d, speed_mps: speed_mps, at: nil, features: features, arrivalSide: nil,
                      known: knownTurns.route == route ? knownTurns.turns : []) != nil { lastTurnDue = Date() }
        let busy = synth.isSpeaking || player.sounding || coachRoom_s < 4 || Date().timeIntervalSince(lastTurnDue) < RoadWarningAnnouncer.clearAfter_s
        // The warnings keep clear of the turn the voice is about to tell: past a silent "continue", as `guide` looks.
        let d = d + maneuvers[step..<VoicePrompt.spokenStep(maneuvers, from: step)].reduce(0) { $0 + $1.distance_m }
        warner.enabled = enabled; warner.muted = muted
        warner.coached = settings.level == .beginner ? [.railCrossing, .schoolZone] : []  // the coach tells a Beginner what to look for there
        guard let p = warner.update(sel, traveled_m: t, toStep_m: d, legSpeed: legSpeed, speed_mps: speed_mps, busy: busy, metric: metric,
                                    measured_mps: measured_mps, margin: SpeedBadge.margin) else { return }
        print(String(format: "VOICE_WARN t=%.1fs toStep=%.0f m muted=%d: %@", Date().timeIntervalSince(t0), d, p.audible ? 0 : 1, p.text))
        fflush(stdout)
        guard p.audible else { return }
        let u = utterance(p.text)
        guard mayPlay else { return }  // a call or Siri has the audio
        NavAudio.shared.activate()
        synth.speak(u)
    }
}
