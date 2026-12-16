import AVFoundation
import Foundation
import Speech

/// LB-065: one spoken sentence, recognized on the device (SFSpeechRecognizer with requiresOnDeviceRecognition; audio never goes
/// to a server). If this iPhone cannot recognize on the device for the language, it fails: there is no server fallback.
/// The sentence ends when the driver taps Done, when the recognizer reports a final result, or after `silence_s` seconds with
/// no new words.
@MainActor
final class SpeechListener {
    enum Failure: Error, Equatable {
        case microphoneDenied, speechDenied, notOnDevice, unavailable, audio(String)
        var message: String {
            switch self {
            case .microphoneDenied: "Microphone access is off. Turn it on for Lowbridge in Settings to speak a trip."
            case .speechDenied: "Speech recognition access is off. Turn it on for Lowbridge in Settings to speak a trip."
            case .notOnDevice: "This iPhone cannot recognize speech without a connection. Lowbridge never sends your voice anywhere, so it cannot listen here."
            case .unavailable: "Speech recognition is not available right now."
            case .audio(let m): "The microphone could not start: \(m)"
            }
        }
    }

    /// Seconds of no new words after which the sentence is taken as finished; at most `maxSeconds` in all.
    static let silence_s = 1.6, maxSeconds = 20.0

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private var limitTimer: Timer?
    private var heard = ""
    private var finished = true
    private var onPartial: ((String) -> Void)?
    private var onEnd: ((String) -> Void)?

    var isListening: Bool { !finished }

    /// Asks for the two permissions the first time (the purpose strings are in Info.plist); returns why not, or nil.
    static func authorize() async -> Failure? {
        let speech = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard speech == .authorized else { return .speechDenied }
        let mic = await AVAudioApplication.requestRecordPermission()
        return mic ? nil : .microphoneDenied
    }

    /// Starts listening. `partial` gets the words so far; `end` gets the whole sentence once, when it is over (also when empty).
    func start(partial: @escaping (String) -> Void, end: @escaping (String) -> Void) throws {
        guard let recognizer, recognizer.isAvailable else { throw Failure.unavailable }
        guard recognizer.supportsOnDeviceRecognition else { throw Failure.notOnDevice }
        stopEngine()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try s.setActive(true)
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak req] buf, _ in req?.append(buf) }
            engine.prepare()
            try engine.start()
        } catch { stopEngine(); throw Failure.audio("\(error.localizedDescription)") }
        request = req; heard = ""; finished = false; onPartial = partial; onEnd = end
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                if let r = result {
                    self.heard = r.bestTranscription.formattedString
                    self.onPartial?(self.heard)
                    self.armSilence()
                    if r.isFinal { self.finish() }
                } else if error != nil { self.finish() }
            }
        }
        limitTimer = Timer.scheduledTimer(withTimeInterval: Self.maxSeconds, repeats: false) { [weak self] _ in Task { @MainActor in self?.finish() } }
    }

    /// The driver tapped Done: the recognizer is told the audio is over and the sentence ends now with what was heard.
    func stop() { finish() }

    func cancel() { onEnd = nil; finish() }

    private func armSilence() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: Self.silence_s, repeats: false) { [weak self] _ in Task { @MainActor in self?.finish() } }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        silenceTimer?.invalidate(); limitTimer?.invalidate()
        request?.endAudio(); task?.cancel(); task = nil; request = nil
        stopEngine()
        let text = heard.trimmingCharacters(in: .whitespacesAndNewlines), end = onEnd
        onEnd = nil; onPartial = nil
        end?(text)
    }

    /// Stops the microphone and gives the audio session back, so the spoken read-back and the guidance prompts start from a clean session.
    private func stopEngine() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
