import AVFoundation
import LowbridgeGuidance
import SwiftUI

/// NAV-14 (US-26): the voices the phone has, and About > Voice.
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

/// ND-1: About > Driving help. How much coaching the driver wants; Proficient (the default) adds nothing. Saved at once.
struct DriverLevelSection: View {
    @State private var voice = RouteModel.shared.voice

    var body: some View {
        Section {
            Picker("Driving help", selection: Binding(get: { voice.settings.level }, set: { voice.settings.level = $0 })) {
                ForEach(DriverLevel.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("driver-level-picker")
            Text(voice.settings.level.blurb).font(.footnote).foregroundStyle(.secondary)
        } header: { Text("Driving help") } footer: {
            Text("Short spoken reminders about US road rules. They tell you what to look for and leave the decision to you; they never say it is safe to go. Turn instructions always come first.")
        }
    }
}

/// About > Voice: voice, volume, alerts only, units, and what happens during calls. Saved at once.
struct VoiceSettingsSection: View {
    @State private var voice = RouteModel.shared.voice
    @State private var voices: [VoiceChoice] = []  // loaded once, off the main thread: listing the phone's voices is slow
    @State private var output = ""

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
            Picker("Distances", selection: Binding(get: { voice.settings.units }, set: { voice.settings.units = $0 })) {
                ForEach(VoiceSettings.Units.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Mute during calls", isOn: Binding(get: { voice.settings.muteOnCalls }, set: { voice.settings.muteOnCalls = $0 }))
            LabeledContent("Plays on", value: output)
            Button("Play a sample") { if !voice.preview() { output = "Voice is muted" } else { output = VoiceCatalog.output() } }
        } header: { Text("Voice") } footer: {
            Text("Prompts play on whatever the phone is connected to: Bluetooth or CarPlay when connected, else the speaker. Music is lowered while a prompt plays.")
        }
        .onAppear { output = VoiceCatalog.output() }
        .task { if voices.isEmpty { voices = await Task.detached { VoiceCatalog.choices() }.value } }
    }
}
