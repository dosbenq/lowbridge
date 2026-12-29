import AVFoundation
import LowbridgeEngine
import LowbridgeGuidance
import SwiftUI

/// NAV-14 (US-26): the voices the phone has, and Settings > Voice.
enum VoiceCatalog {
    static func choices() -> [VoiceChoice] {
        VoiceChoice.english(AVSpeechSynthesisVoice.speechVoices().map {
            VoiceChoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality.rawValue)
        })
    }
    /// The chosen voice, or (nothing chosen, or it was deleted in Settings) the best installed en-US one.
    static func voice(_ id: String?) -> AVSpeechSynthesisVoice? {
        id.flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-US" }.max { $0.quality.rawValue < $1.quality.rawValue }
    }
    /// Where a prompt would play now: the phone's speaker, Bluetooth, CarPlay, headphones.
    static func output() -> String {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let o = outs.first else { return "No output" }
        switch o.portType {
        case .builtInSpeaker: return "iPhone speaker"
        case .carAudio: return "CarPlay"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE: return "Bluetooth: \(o.portName)"
        case .headphones, .usbAudio: return o.portName
        default: return o.portName
        }
    }
}

/// ND-1: Settings > Driving help. How much coaching the driver wants; Proficient (the default) adds nothing. Saved at once.
struct DriverLevelSection: View {
    @State private var voice = RouteModel.shared.voice
    @State private var showCards = false

    var body: some View {
        Section {
            Picker("Driving help", selection: Binding(get: { voice.settings.level }, set: { voice.settings.level = $0 })) {
                ForEach(DriverLevel.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("driver-level-picker")
            Text(voice.settings.level.blurb).font(.footnote).foregroundStyle(.secondary)
            if voice.settings.level.coaches {
                Picker("While driving", selection: Binding(get: { voice.mode }, set: { voice.mode = $0 })) {
                    ForEach(SoundMode.choices(voice.settings.level), id: \.self) { Text($0.title(voice.settings.level)).tag($0) }
                }
                .accessibilityIdentifier("sound-mode-picker")
                ForEach(CoachSoundRow.all(voice.settings.level)) { r in CoachSoundRow(sound: r) { voice.sample(r.play) } }
                Button("Road rule cards") { showCards = true }.accessibilityIdentifier("rule-cards-open")
            }
        } header: { Text("Driving help") } footer: {
            Text("The sounds, words and cards tell you what to do with the car and where to look, and leave the decision to you. They never say it is safe to go.")
        }
        .sheet(isPresented: $showCards) { RuleCardsList() }
    }
}

/// One of the four sounds, with what it means. A tap plays it.
struct CoachSoundRow: View {
    struct Sound: Identifiable { var id: String, title: String, meaning: String, symbol: String, play: CoachSound }
    static func all(_ level: DriverLevel) -> [Sound] {
        let look = Sound(id: "look", title: "Look", meaning: "A double knock, from the side to check", symbol: "eye.fill", play: .lookLeft)
        guard level == .beginner else { return [look] }  // the only one New to US driving uses
        return [.init(id: "ready", title: "Get ready", meaning: "Two rising notes: a turn is next, signal", symbol: "arrow.turn.up.right", play: .ready),
                .init(id: "slow", title: "Slow down", meaning: "Two falling notes: a sign, tracks or a school", symbol: "tortoise.fill", play: .slow), look,
                .init(id: "on-track", title: "On track", meaning: "A soft chord: the turn is behind you", symbol: "checkmark", play: .onTrack)]
    }
    var sound: Sound
    var play: () -> Void

    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                Image(systemName: sound.symbol).font(.body.weight(.bold)).foregroundStyle(Theme.coachInk.color).frame(width: 34, height: 34).background(Theme.coachFill.color, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sound.title).foregroundStyle(.primary)
                    Text(sound.meaning).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.circle").font(.title3)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play \(sound.title). \(sound.meaning)").accessibilityIdentifier("sound-\(sound.id)")
    }
}

/// Settings > Voice: voice, volume, alerts only, units, and what happens during calls. Saved at once.
struct VoiceSettingsSection: View {
    @State private var voice = RouteModel.shared.voice
    @State private var voices: [VoiceChoice] = []  // loaded once, off the main thread: listing the phone's voices is slow
    @State private var output = ""
    @AppStorage(BreakReminder.key) private var breakReminders = true

    var body: some View {
        Section {
            Picker("Voice", selection: Binding(get: { voice.settings.voiceID ?? "" }, set: { voice.settings.voiceID = $0.isEmpty ? nil : $0 })) {
                Text("Best installed").tag("")
                ForEach(voices) { Text("\($0.name) (\($0.qualityLabel), \($0.language))").tag($0.id) }
            }
            .accessibilityIdentifier("voice-picker")
            Text(VoiceChoice.downloadHint).font(.footnote).foregroundStyle(.secondary)
            HStack {
                Image(systemName: "speaker.fill")
                Slider(value: Binding(get: { voice.settings.volume }, set: { voice.settings.volume = $0 }), in: VoiceSettings.volumeRange)
                    .accessibilityIdentifier("voice-volume")
                Image(systemName: "speaker.wave.3.fill")
            }
            Text("Guidance volume, as a share of the media volume you have set with the volume buttons: \(Int(voice.settings.volume * 100)) %.")
                .font(.footnote).foregroundStyle(.secondary)
            Toggle("Alerts only", isOn: Binding(get: { voice.settings.alertsOnly }, set: { voice.settings.alertsOnly = $0 }))
            Text("Speak road warnings and arrival, not each turn.").font(.footnote).foregroundStyle(.secondary)
            if voice.settings.level == .proficient {
                Toggle("Say less on roads you know", isOn: Binding(get: { voice.settings.shortOnKnownRoads }, set: { voice.settings.shortOnKnownRoads = $0 }))
                    .accessibilityIdentifier("voice-short-known")
                Text("At a junction you have driven the same way at least 5 times: one short prompt at the turn, and one half a mile before it on a freeway. Warnings are not changed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Picker("Distances", selection: Binding(get: { voice.settings.units }, set: { voice.settings.units = $0 })) {
                ForEach(VoiceSettings.Units.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Mute during calls", isOn: Binding(get: { voice.settings.muteOnCalls }, set: { voice.settings.muteOnCalls = $0 }))
            Toggle("Break reminders", isOn: $breakReminders).accessibilityIdentifier("break-reminders")
            Text("After two hours of driving without a stop of ten minutes or more, a short spoken reminder with the next rest stop, if there is one. Silent while the voice is muted.")
                .font(.footnote).foregroundStyle(.secondary)
            LabeledContent("Plays on", value: output)
            Button("Play a sample") { if !voice.preview() { output = "Voice is muted" } else { output = VoiceCatalog.output() } }
        } header: { Text("Voice") } footer: {
            Text("Prompts play on whatever the phone is connected to: Bluetooth or CarPlay when connected, else the speaker. Music is lowered while a prompt plays.")
        }
        .onAppear { output = VoiceCatalog.output() }
        .task { if voices.isEmpty { voices = await Task.detached { VoiceCatalog.choices() }.value } }
    }
}

// MARK: ND-3, ND-4: rule cards, and the look at the route before and after a drive

/// All the rule cards, one tap each. Opened from Settings, the pre-drive summary and the recap: never over the map while driving.
struct RuleCardsList: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(RuleCards.all) { c in
                DisclosureGroup(c.title) {
                    Text(c.text).font(.body).fixedSize(horizontal: false, vertical: true)
                        .onAppear { RuleCards.markSeen(c.topic) }
                }
            }
            .navigationTitle("Road rule cards").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .accessibilityIdentifier("rule-cards")
    }
}

struct RuleCardSheet: View {
    var card: RuleCard
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(card.title).font(.title2.weight(.semibold))
            Text(card.text).font(.title3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
        }
        .padding(20)
        .presentationDetents([.medium, .large])
        .onAppear { RuleCards.markSeen(card.topic) }
        .accessibilityIdentifier("rule-card")
    }
}

extension RouteModel {
    /// What on this route a new driver may want a rule card for (ND-4).
    var coachItems: [CoachSummary.Item] {
        guard let r = route else { return [] }
        var at = 0.0
        let steps = r.maneuvers.map { m -> CoachSummary.Step in
            at += m.distance_before_m
            return CoachSummary.Step(type: m.type, modifier: m.modifier, at_m: at, inNYC: Coaching.inNewYorkCity(latitude: m.location.lat, longitude: m.location.lon))
        }
        return CoachSummary.items(steps: steps, warnings: roadWarningList)
    }
}

/// Beginner, before the drive: what is on the route, each with its rule card, and the school-bus reminder on weekdays.
/// After the drive (`after`): the same list, 20 seconds, no scoring; New to US driving gets only the cards it has not seen yet.
struct CoachBriefing: View {
    var model: RouteModel
    var after = false
    @State private var card: RuleCard?

    var body: some View {
        let level = model.voice.settings.level
        let seen = RuleCards.seen()
        let items = model.coachItems.filter { level == .beginner || !seen.contains($0.topic) }
        let bus = !after && level == .beginner ? CoachSummary.schoolBusReminder(weekday: Calendar.current.component(.weekday, from: model.departureDate)) : nil
        if (level == .beginner || (after && level == .newToUS)) && (!items.isEmpty || bus != nil) {
            VStack(alignment: .leading, spacing: 6) {
                if let s = CoachSummary.sentence(items, lead: after ? (level == .beginner ? "On this drive" : "New rule cards from this drive") : "On this route") {
                    Text(s).font(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(items) { i in Button(RuleCards.card(i.topic, inNYC: i.inNYC).title) { card = RuleCards.card(i.topic, inNYC: i.inNYC) }.buttonStyle(.bordered).controlSize(.small) } }
                    }
                }
                if let bus {
                    Button(bus) { card = RuleCards.card(.schoolBus) }.font(Theme.Text.secondary)
                }
            }
            .accessibilityIdentifier(after ? "coach-recap" : "coach-preview")
            .sheet(item: $card) { RuleCardSheet(card: $0) }
        }
    }
}
