import AVFoundation
import Foundation
import LowbridgeMic

/// The microphone, open: a recording audio session and a tap on a new engine. Spoken directions are held while it is open, so
/// nothing moves the session to playback in the middle of a sentence. A failure to start throws; it never ends the app.
@MainActor
final class MicCapture {
    /// A new engine each time: one made under the playback session keeps that session's input format, and tapping it crashed.
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var stopped = false

    /// `lost`: the audio route changed under the capture (Bluetooth connected or dropped) and no more sound arrives.
    init(tap: @escaping AVAudioNodeTapBlock, lost: @escaping @MainActor () -> Void) throws {
        NavAudio.shared.holdForMic()
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try s.setActive(true)
            try LBMicCapture.start(engine, tap: tap)
        } catch {
            stop()
            throw error
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, !self.stopped, !self.engine.isRunning { lost() } }
        }
    }

    /// Stops the microphone and gives the audio session back, so the read-back and the guidance prompts start from a clean session.
    func stop() {
        guard !stopped else { return }
        stopped = true
        if let observer { NotificationCenter.default.removeObserver(observer) }
        LBMicCapture.stop(engine)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        NavAudio.shared.releaseMic()
    }
}
