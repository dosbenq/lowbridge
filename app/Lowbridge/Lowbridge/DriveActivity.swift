import ActivityKit
import LowbridgeGuidance
import QuartzCore
import UIKit

/// Puts the drive on the Lock Screen and in the Dynamic Island (a Live Activity, drawn by LiveActivity/LowbridgeLiveActivity.swift).
/// Local only: no push, no server, so it works with a free Apple ID. It is an extra: where Live Activities are off in Settings, the
/// start fails or the extension was left out of the build, the drive goes on exactly as without it.
///
/// iOS only lets an app start one while it is in front; updates then continue with the screen locked, on the same fixes as the voice.
/// Swiped away by the driver: it stays away until the next drive. Ended by iOS after 8 hours: a new one the next time the app is in front.
@MainActor
final class DriveActivity {
    static let shared = DriveActivity()

    private var activity: Activity<DriveActivityAttributes>?
    private var pacer = LockScreenPacer()
    private var done = false      // swiped away, or arrived: nothing more for this drive
    private var failed = false    // a start was refused: not asked again until the app comes to the front again
    private var sending: Task<Void, Never>?

    private init() {}

    /// A drive starts (also over one still showing).
    func start(_ model: RouteModel) {
        end()
        sync(model)
    }

    /// The app came to the front: the moment a missed start can be made good, and what a killed drive left behind is cleared.
    func appActive(_ model: RouteModel) {
        failed = false
        if model.navigating { sync(model) } else { end() }
    }

    /// Every fix while navigating.
    func sync(_ model: RouteModel) {
        guard model.navigating else { return }
        switch activity?.activityState {
        case .dismissed?: activity = nil; done = true
        case .ended?: activity = nil  // iOS's time limit
        default: break
        }
        guard !done else { return }
        let reading = read(model)
        guard let a = activity else { return begin(reading, model) }
        if reading.phase == .arrived {  // the last word stays a few minutes, or until Done
            let last = content(reading, model)
            activity = nil; done = true
            send { await a.end(last, dismissalPolicy: .after(.now + 300)) }
        } else if pacer.take(reading, at: CACurrentMediaTime()) {
            let next = content(reading, model)
            send { await a.update(next) }
        }
    }

    /// The drive is over: everything off the Lock Screen at once.
    func end() {
        activity = nil; done = false; failed = false; pacer = LockScreenPacer()
        let all = Activity<DriveActivityAttributes>.activities  // read now: one started after this call is not among them
        guard !all.isEmpty else { return }
        send { for a in all { await a.end(nil, dismissalPolicy: .immediate) } }
    }

    private func begin(_ reading: LockScreenDirections, _ model: RouteModel) {
        guard !failed, reading.phase != .arrived, UIApplication.shared.applicationState == .active,
              ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let old = Activity<DriveActivityAttributes>.activities  // one iOS ended at its time limit: not two cards
        if !old.isEmpty { send { for a in old { await a.end(nil, dismissalPolicy: .immediate) } } }
        do {
            activity = try Activity.request(attributes: DriveActivityAttributes(), content: content(reading, model), pushType: nil)
            pacer = LockScreenPacer()
            _ = pacer.take(reading, at: CACurrentMediaTime())
        } catch {
            failed = true
            NSLog("LIVEACTIVITY not started: %@", error.localizedDescription)
        }
    }

    /// One at a time and in order, so an older update never lands after a newer one.
    private func send(_ work: @escaping () async -> Void) {
        let before = sending
        sending = Task { await before?.value; await work() }
    }

    private func read(_ model: RouteModel) -> LockScreenDirections {
        let session = model.arrivalSession
        return LockScreenDirections.of(model.route?.maneuvers ?? [], progress: model.progress, lost: model.lostRoute && !session.latched,
                                       rerouting: model.rerouting, latched: session.latched, side: session.side, partial: model.routeIsPartial,
                                       arrival: model.arrival, rest_m: model.stretch?.rest_m ?? 0, beginner: model.voice.settings.level == .beginner)
    }

    private func content(_ r: LockScreenDirections, _ model: RouteModel) -> ActivityContent<DriveActivityAttributes.ContentState> {
        let ms = model.route?.maneuvers ?? []
        let symbol = { (i: Int?) in i.flatMap { ms.indices.contains($0) ? ms[$0].symbol : nil } }
        let sign = switch r.phase {
        case .arrived, .stop: "flag.checkered"
        case .offRoute: "arrow.triangle.2.circlepath"
        case .waiting: "location"
        case .driving: "arrow.up"
        }
        let state = DriveActivityAttributes.ContentState(symbol: symbol(r.step) ?? sign, distance: r.distance, words: r.words, detail: r.detail,
                                                         thenSymbol: symbol(r.thenStep) ?? "arrow.up", thenWords: r.thenWords, arrival: r.arrival, left: r.left)
        return ActivityContent(state: state, staleDate: .now + LockScreenPacer.staleAfter_s)
    }
}
