import SwiftUI
import WatchConnectivity
import WatchKit

/// The next turn, its distance and the arrival time while the iPhone navigates, with a tap before a turn. The iPhone does the
/// navigating (app/Lowbridge `WatchLink`); the watch only shows what it is sent. It taps while it is on screen: watchOS does not
/// let an app play haptics from the background without a workout session.
@main
struct LowbridgeWatchApp: App {
    @State private var link = PhoneLink()
    var body: some Scene {
        WindowGroup { TurnView(link: link) }
    }
}

@MainActor @Observable
final class PhoneLink: NSObject, WCSessionDelegate {
    private(set) var card = WatchCard.idle
    @ObservationIgnored private var tapped: String?

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func take(_ c: WatchCard) {
        guard c.sentAt >= card.sentAt else { return }  // the context can arrive after a newer message
        card = c
        NSLog("WATCH card %@ %@ %@", c.phase.rawValue, c.distance, c.road)
        guard let tap = c.tap, tap != tapped, Date().timeIntervalSince1970 - c.sentAt < WatchCard.tapLate_s else { return }
        tapped = tap
        WKInterfaceDevice.current().play(.notification)
        NSLog("WATCH haptic %@", tap)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        guard let c = WatchCard(message: session.receivedApplicationContext) else { return }
        Task { @MainActor in take(c) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let c = WatchCard(message: message) else { return }
        Task { @MainActor in take(c) }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let c = WatchCard(message: context) else { return }
        Task { @MainActor in take(c) }
    }
}
