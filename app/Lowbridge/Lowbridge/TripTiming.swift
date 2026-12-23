import Foundation
import LowbridgeEngine

/// NAV-22 (US-31): when the trip starts or must end. `.now` is the default; the other two are the route-choice screen's depart-at and arrive-by.
enum TripTiming: Equatable {
    case now
    case departAt(Date)
    case arriveBy(Date)

    var isNow: Bool { self == .now }

    /// "Leave now", "Depart 3:30 PM" or "Arrive by 8:00 AM" (with the day when it is not today).
    var label: String {
        switch self {
        case .now: return "Leave now"
        case .departAt(let d): return "Depart " + Self.clock(d)
        case .arriveBy(let d): return "Arrive by " + Self.clock(d)
        }
    }

    static func clock(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let t = d.formatted(date: .omitted, time: .shortened)
        if cal.isDate(d, inSameDayAs: now) { return t }
        if cal.isDate(d, inSameDayAs: cal.date(byAdding: .day, value: 1, to: now) ?? now) { return "tomorrow " + t }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) + " " + t
    }

    /// Launch arguments for tests and screenshots: `-departAt 2026-12-23T08:00:00-05:00` or `-arriveBy ...`.
    static func fromLaunchArguments() -> TripTiming {
        let u = UserDefaults.standard, f = ISO8601DateFormatter()
        if let s = u.string(forKey: "arriveBy"), let d = f.date(from: s) { return .arriveBy(d) }
        if let s = u.string(forKey: "departAt"), let d = f.date(from: s) { return .departAt(d) }
        return .now
    }
}

/// The departure the route requests carry. `RouteService` builds requests on the engine's queue, so this is lock-guarded, not main-actor state.
/// It only ever gives a time in the future: "now" is the engine's default, and guidance (reroutes, along-route search) always plans from now.
final class DepartureOverride: @unchecked Sendable {
    static let shared = DepartureOverride()
    private let lock = NSLock()
    private var _departAt: Date?, _arriveBy: Date?, _explicit: Date?, _hint = 0.0, _suspended = false

    /// The chosen timing (`.now` clears everything).
    func set(_ t: TripTiming) {
        lock.lock(); defer { lock.unlock() }
        _explicit = nil; _hint = 0
        switch t {
        case .now: _departAt = nil; _arriveBy = nil
        case .departAt(let d): _departAt = d; _arriveBy = nil
        case .arriveBy(let d): _departAt = nil; _arriveBy = d
        }
    }
    /// While navigating the plan is the car's: requests leave now.
    var suspended: Bool { get { lock.lock(); defer { lock.unlock() }; return _suspended } set { lock.lock(); _suspended = newValue; lock.unlock() } }
    /// The departure the arrive-by solver is trying (or settled on).
    func setExplicit(_ d: Date?, hint: Double? = nil) { lock.lock(); _explicit = d; if let hint { _hint = hint }; lock.unlock() }

    /// The departure a request sent now would carry; nil: leave now.
    func departure(now: Date = Date()) -> Date? {
        lock.lock(); defer { lock.unlock() }
        guard !_suspended else { return nil }
        let d: Date?
        if let e = _explicit { d = e } else if let a = _departAt { d = a } else if let a = _arriveBy { d = a.addingTimeInterval(-_hint) } else { d = nil }
        guard let d, d.timeIntervalSince(now) > 60 else { return nil }
        return d
    }

    /// ISO 8601 with the device's offset, as `departure_time` wants it.
    var iso: String? {
        departure().map { d in
            let f = ISO8601DateFormatter(); f.timeZone = .current; f.formatOptions = [.withInternetDateTime]
            return f.string(from: d)
        }
    }
}
