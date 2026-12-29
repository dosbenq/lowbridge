import AVFoundation
import LowbridgeGuidance
import Observation

/// Beginner driving, as heard and seen: plays the sound of a cue, and lights each check on the card and at the edge of the screen as its
/// words come up. What to say and when is `MomentCoach` (app/Guidance); the words are spoken by `VoiceGuide`.
@MainActor @Observable
final class CoachPlayer: NSObject, AVAudioPlayerDelegate {
    /// The card under the turn card, and the part of the route to slow down on (metres from its start).
    private(set) var card: CoachCard?
    private(set) var slowZone: ClosedRange<Double>?
    /// The check that is lit on the card.
    private(set) var active = 0
    /// A light at the edge of the screen, on the side to check; a new id is a new flash.
    private(set) var glow = Glow(id: 0, side: .both)
    struct Glow: Equatable { var id: Int, side: CoachSide }

    @ObservationIgnored var volume: Float = 1
    /// The last sound has ended: the music may come back up if nothing is being said.
    @ObservationIgnored var onEnd: () -> Void = {}
    @ObservationIgnored private var players: [CoachSound: AVAudioPlayer] = [:]
    @ObservationIgnored private var checks: [CoachCheck] = []
    @ObservationIgnored private var starts: [Int] = []  // where each check's words begin in the spoken line
    @ObservationIgnored private var audible = false
    @ObservationIgnored private var stepping: Task<Void, Never>?

    /// The words follow the start of the sound by this much.
    static let wordsAfter_s = 0.4

    var sounding: Bool { players.values.contains(where: \.isPlaying) }

    /// Takes over what `coach` shows, on every fix.
    func show(_ coach: MomentCoach) {
        if card != coach.card { card = coach.card; stepping?.cancel(); checks = []; starts = []; active = 0 }  // another card: its checks start over
        if slowZone != coach.slowZone { slowZone = coach.slowZone }
    }

    /// `audible`: sounds are on. `spoken`: the line is being said, so the checks follow the voice (`spoke`); if not, a clock.
    func begin(_ c: MomentCoach.Cue, audible: Bool, spoken: Bool) {
        self.audible = audible
        if audible, let s = c.sound { play(s) }
        guard let first = c.checks.first else { return }  // a sound alone ("on track", a lane move) leaves the card's checks lighting up
        stepping?.cancel()
        checks = c.checks; active = 0
        flash(first.side)
        let line = (c.line ?? "") as NSString
        var from = 0
        starts = checks.map { k in
            let r = line.range(of: k.words, range: NSRange(location: from, length: line.length - from))
            if r.location != NSNotFound { from = r.location + r.length }
            return r.location == NSNotFound ? from : r.location
        }
        guard !spoken, checks.count > 1 else { return }
        let gap = 1.4  // one check is on the card at a time: with no voice to follow, each stays long enough to read
        stepping = Task { [weak self, count = checks.count] in
            for i in 1..<count {
                try? await Task.sleep(for: .seconds(gap))
                guard !Task.isCancelled else { return }
                self?.light(i)
            }
        }
    }

    /// The voice has come to character `location` of the line.
    func spoke(_ location: Int) {
        guard let i = starts.lastIndex(where: { $0 <= location }), i > active, i < checks.count else { return }
        light(i)
    }

    private func light(_ i: Int) {
        active = i
        guard checks[i].side != .both else { return }
        flash(checks[i].side)
        if audible { play(checks[i].side.sound) }
    }

    private func flash(_ side: CoachSide) { glow = Glow(id: glow.id + 1, side: side) }

    /// `VoiceGuide` has made the audio session ready.
    func play(_ s: CoachSound) {
        guard let p = player(s) else { return }
        p.volume = volume; p.currentTime = 0
        p.play()
    }

    private func player(_ s: CoachSound) -> AVAudioPlayer? {
        if let p = players[s] { return p }
        guard let url = Bundle.main.url(forResource: s.rawValue, withExtension: "wav", subdirectory: "CoachSounds"), let p = try? AVAudioPlayer(contentsOf: url) else {
            NSLog("COACH no sound file for %@", s.rawValue); return nil
        }
        p.delegate = self  // no `prepareToPlay`: it takes the audio session, and would stop the driver's music
        players[s] = p
        return p
    }

    /// Opens the files before the first one is due.
    func prepare() { CoachSound.allCases.forEach { _ = player($0) } }

    /// A call, a lost output or the end of the drive.
    func silence() { stepping?.cancel(); players.values.forEach { $0.stop() } }

    func reset() { silence(); checks = []; starts = []; active = 0; card = nil; slowZone = nil }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully: Bool) { Task { @MainActor in if !sounding { onEnd() } } }
}
