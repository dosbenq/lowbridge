import Foundation
import LowbridgeEngine

/// What the Lock Screen and the Dynamic Island say during a drive: the next turn, the one after it and when the trip ends. The same
/// reading as the driving header (`NextTurns`), in fewer words. Pure, tested here; the app sends it to its Live Activity
/// (DriveActivity.swift), which only draws it.
public struct LockScreenDirections: Equatable {
    public enum Phase: Equatable { case waiting, driving, offRoute, stop, arrived }
    public var phase: Phase
    public var step: Int?          // the maneuver whose arrow is shown; nil: the phase has its own sign
    public var distance = ""       // to that turn; empty when there is none to give
    public var words: String       // "Right on West Main Street"
    public var detail = ""         // the side of the street, at the arrival
    public var thenStep: Int?
    public var thenWords = ""
    public var arrival: Date?      // to the minute, so a second's change in the estimate is not news
    public var left = ""           // the way still to go

    /// `latched`: the drive has arrived (`ArrivalSession`). `partial`: only the first stretch of a long trip is planned, `rest_m` the rest.
    public static func of(_ ms: [Maneuver], progress p: GuidanceProgress?, lost: Bool, rerouting: Bool, latched: Bool, side: StreetSide?,
                          partial: Bool, arrival: Date?, rest_m: Double = 0, beginner: Bool = false) -> LockScreenDirections {
        if !partial && (latched || p?.arrived == true) {
            return .init(phase: .arrived, words: "You have arrived", detail: side.map(ArrivalSide.sentence) ?? "")
        }
        if lost {  // no turn or distance from the route the car has left
            let new = beginner ? "Finding a new way" : "Finding a new route"
            return .init(phase: .offRoute, words: rerouting ? new : "Off the route")
        }
        guard let p, let next = NextTurns.of(ms, step: p.step, toStep_m: p.toStep_m, endIsDestination: !partial) else {
            return .init(phase: .waiting, words: "Waiting for your location")
        }
        var out = LockScreenDirections(phase: .driving, step: next.index, words: NextTurns.words(ms, next.index))
        if let s = p.stopArrival {
            out.phase = .stop; out.step = nil; out.words = "Stop \(s)"
        } else {
            out.distance = distanceWords(next.toTurn_m)
            if partial && ms[next.index].type == "arrive" { out.words = "Planning the rest of the trip" }
            if let t = next.then { out.thenStep = t.index; out.thenWords = t.words }
        }
        out.left = distanceWords(p.remaining_m + rest_m)
        out.arrival = arrival.map { Date(timeIntervalSinceReferenceDate: ($0.timeIntervalSinceReferenceDate / 60).rounded() * 60) }
        return out
    }

    /// As the header writes a distance, but in 50 ft steps close in: a locked phone is not redrawn for every few feet.
    public static func distanceWords(_ m: Double) -> String {
        let mi = m / 1609.344
        return mi < 0.1 ? "\(max(Int((m * 3.28084 / 50).rounded()), 1) * 50) ft" : String(format: mi < 10 ? "%.1f mi" : "%.0f mi", mi)
    }
}

/// When a new reading is worth sending: at once for a new turn or a new state, at most once a second otherwise, and once a minute
/// with nothing new so that the Lock Screen does not call a standing car's directions out of date.
public struct LockScreenPacer {
    public static let minGap_s = 1.0, refresh_s = 60.0
    /// How long after the last send the directions on screen are marked as no longer updating (the app was closed, or lost its fixes).
    public static let staleAfter_s = 180.0
    private var last: LockScreenDirections?
    private var sentAt = 0.0

    public init() {}

    /// `now`: seconds on any steady clock. True: send it (and it is remembered as sent).
    public mutating func take(_ next: LockScreenDirections, at now: Double) -> Bool {
        if let l = last, now - sentAt < Self.refresh_s {
            guard next != l else { return false }
            guard now - sentAt >= Self.minGap_s || next.step != l.step || next.phase != l.phase else { return false }
        }
        last = next; sentAt = now
        return true
    }
}
