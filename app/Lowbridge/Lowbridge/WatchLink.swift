import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import WatchConnectivity

/// Sends the next turn and the arrival time to the watch app (app/Watch) while the iPhone navigates. Does nothing without a paired
/// Apple Watch that has the app, and needs no capability, so the iPhone build and its signing are the same without one.
/// What to send and when to tap are in `WatchFeed` (app/Guidance).
@MainActor
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()
    private var feed = WatchFeed()
    private var session: WCSession?

    /// At launch.
    func activate() {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        s.delegate = self; s.activate()
        session = s
    }

    private var ready: WCSession? {
        guard let s = session, s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return nil }
        return s
    }

    /// Every fix while navigating.
    func update(_ model: RouteModel, _ p: GuidanceProgress, speed_mps: Double) {
        guard ready != nil, let r = model.route, !r.maneuvers.isEmpty else { return }
        let m = r.maneuvers[min(p.step, r.maneuvers.count - 1)]
        let arrival = model.arrival?.timeIntervalSince1970
        var card = WatchCard(phase: .driving, symbol: m.symbol, distance: RoutePanel.distance(p.toStep_m), road: WatchCard.roadLine(m), arrival: arrival)
        var turn: (maneuver: Maneuver, to_m: Double)? = (m, p.toStep_m)
        if model.arrivalSession.latched || (p.arrived && !model.routeIsPartial) {
            card = WatchCard(phase: .arrived, symbol: "flag.checkered", road: model.destinationName ?? "Destination")
            turn = nil
        } else if model.rerouting {
            card = WatchCard(phase: .rerouting, arrival: arrival)
            turn = nil
        } else if let stop = p.stopArrival {
            card.symbol = "flag.checkered"; card.distance = "Stop \(stop)"
        }
        if let out = feed.next(card, turn: turn, speed_mps: speed_mps, now: Date().timeIntervalSince1970) { send(out) }
    }

    /// Guidance ended.
    func end() {
        feed.reset()
        var card = WatchCard.idle
        card.sentAt = Date().timeIntervalSince1970
        send(card)
    }

    private func send(_ card: WatchCard) {
        guard let s = ready else { return }
        let message = card.message
        if s.isReachable { s.sendMessage(message, replyHandler: nil) { NSLog("WATCH send failed: %@", $0.localizedDescription) } }
        try? s.updateApplicationContext(message)  // the latest card, for when the watch app opens
        if let tap = card.tap { NSLog("WATCH tap %@ reachable=%d", tap, s.isReachable ? 1 : 0) }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        NSLog("WATCH session state=%d paired=%d installed=%d", state.rawValue, session.isPaired ? 1 : 0, session.isWatchAppInstalled ? 1 : 0)
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }  // the user switched watches
}
