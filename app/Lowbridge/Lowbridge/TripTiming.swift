import Foundation
import LowbridgeEngine
import LowbridgeTripPlanner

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

extension DepartureOverride {
    /// The chosen timing (`.now` clears everything).
    func set(_ t: TripTiming) {
        switch t {
        case .now: set(departAt: nil, arriveBy: nil)
        case .departAt(let d): set(departAt: d, arriveBy: nil)
        case .arriveBy(let d): set(departAt: nil, arriveBy: d)
        }
    }
}
