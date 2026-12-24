import Foundation

/// What the watch shows while the iPhone navigates. Foundation only: the watch app (app/Watch) compiles this one file too.
public struct WatchCard: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case idle, driving, rerouting, arrived }
    public var phase: Phase
    public var symbol = ""        // SF Symbol of the next turn
    public var distance = ""      // to it, as the iPhone writes it
    public var road = ""          // the road or exit to take
    public var arrival: Double?   // arrival time, seconds since 1970
    public var tap: String?       // new for each turn: the watch taps once for it
    public var sentAt = 0.0       // seconds since 1970

    public init(phase: Phase, symbol: String = "", distance: String = "", road: String = "", arrival: Double? = nil) {
        self.phase = phase; self.symbol = symbol; self.distance = distance; self.road = road; self.arrival = arrival
    }

    public static let idle = WatchCard(phase: .idle)
    /// The iPhone sends at least every 10 s while it drives, so this long without news means the link is down.
    public static let stale_s = 30.0
    /// A tap that arrives later than this after it was sent would be for a turn already made.
    public static let tapLate_s = 8.0

    private static let key = "card"
    /// As a WatchConnectivity message or application context.
    public var message: [String: Any] { (try? JSONEncoder().encode(self)).map { [Self.key: $0] } ?? [:] }
    public init?(message: [String: Any]) {
        guard let d = message[Self.key] as? Data, let c = try? JSONDecoder().decode(WatchCard.self, from: d) else { return nil }
        self = c
    }
}
