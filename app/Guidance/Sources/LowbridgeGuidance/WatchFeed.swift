import Foundation
import LowbridgeEngine

/// Decides which cards go to the watch and when the wrist is tapped. Pure, so `swift test` covers it; the app's `WatchLink` sends.
public struct WatchFeed: Sendable {
    public static let heartbeat_s = 10.0
    private var last: WatchCard?
    private var lastSent = 0.0
    private var tapped: Set<String> = []  // turns already tapped for, by place, so a reroute does not tap the same turn again

    public init() {}
    public mutating func reset() { self = WatchFeed() }

    /// How far ahead of a turn the wrist is tapped: about 10 s of driving, within 80 to 400 m.
    public static func tapDistance(speed_mps: Double) -> Double {
        speed_mps >= 0 ? min(max(speed_mps * 10, 80), 400) : 150
    }

    /// One fix's card. `turn`: the upcoming maneuver and the metres to it (nil when there is none to tap for). Returns the card to
    /// send, or nil when the watch already shows the same and heard from the phone recently.
    public mutating func next(_ card: WatchCard, turn: (maneuver: Maneuver, to_m: Double)?, speed_mps: Double, now: Double) -> WatchCard? {
        var out = card
        if card.phase == .driving, let t = turn, t.maneuver.type != "depart", t.maneuver.type != "continue",
           t.to_m <= Self.tapDistance(speed_mps: speed_mps) {
            let id = String(format: "%@ %.4f %.4f", t.maneuver.type, t.maneuver.location.lat, t.maneuver.location.lon)
            if tapped.insert(id).inserted { out.tap = id }
        }
        out.sentAt = now
        guard out.tap != nil || !Self.same(out, last) || now - lastSent >= Self.heartbeat_s else { return nil }
        last = out; lastSent = now
        return out
    }

    /// The same on screen: the arrival time counts by the minute it shows.
    private static func same(_ a: WatchCard, _ b: WatchCard?) -> Bool {
        guard let b else { return false }
        func minute(_ t: Double?) -> Int? { t.map { Int($0 / 60) } }
        return a.phase == b.phase && a.symbol == b.symbol && a.distance == b.distance && a.road == b.road && minute(a.arrival) == minute(b.arrival)
    }
}

extension WatchCard {
    /// The short road line for a maneuver: "Exit 4A · Duke Street", the road, or the whole instruction when it names none.
    public static func roadLine(_ m: Maneuver) -> String {
        let road = m.road.isEmpty ? m.street_name : m.road
        if m.type == "arrive" { return "Destination" }
        if !m.exit_ref.isEmpty { return road.isEmpty ? "Exit \(m.exit_ref)" : "Exit \(m.exit_ref) · \(road)" }
        return road.isEmpty ? m.instruction : road
    }
}
