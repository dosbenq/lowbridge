// The live trip's timetable and deadline check (NAV-25, US-33, LB-078): when each stop is reached, and whether the trip makes the
// "arrive by" time with spare minutes or misses it. Pure (Foundation only). The rules are the solver's own (trip_plan.md "Rules"):
// 5 minutes at each stop, a buffer of 10% of the driving time (5 to 15 minutes), `SolverConfig`, so the sheet and the voice plan agree.
import Foundation

public struct ScheduleLeg: Equatable {
    /// Where the leg ends: the stop's name, or the destination's.
    public let to: String
    public let distanceM: Double, durationS: Double
    public init(to: String, distanceM: Double, durationS: Double) { self.to = to; self.distanceM = distanceM; self.durationS = durationS }
}

public struct ScheduleRow: Equatable, Identifiable {
    public var id: Int { index }
    /// 0-based position among the legs; the last row is the destination.
    public let index: Int
    public let name: String
    public let isDestination: Bool
    public let arrive: Date
    /// When the car leaves again (after the stop time); the destination has none.
    public let leave: Date?
    public let legDurationS: Double, legDistanceM: Double
}

/// The deadline check. `spareMin` is the deadline minus the arrival in whole minutes of the times shown (negative: late).
public struct DeadlineCheck: Equatable {
    public let deadline: Date, arrival: Date
    public let spareMin: Int, bufferMin: Int
    public let status: DeadlineStatus
    /// The latest time to leave and still arrive with the buffer.
    public let leaveBy: Date
    /// For a tight or late trip: the deadline this trip can make with the buffer (rounded up to 5 minutes).
    public let achievableDeadline: Date?
}

public struct TripSchedule: Equatable {
    public let departure: Date
    public let rows: [ScheduleRow]
    public let arrival: Date
    public let driveS: Double, stopS: Double
    /// The whole trip as the header says it: the drive and the stop time, and the distance.
    public var totalS: Double { driveS + stopS }
    public let distanceM: Double
    public let deadline: DeadlineCheck?

    /// - `departure`: when the car leaves (now, or the planned time).
    /// - `legs`: one per stop and one to the destination, as the engine's route reports them (`Route.legs`).
    public init(departure: Date, legs: [ScheduleLeg], deadline: Date? = nil, config: SolverConfig = SolverConfig()) {
        self.departure = departure
        var t = departure, rows: [ScheduleRow] = []
        for (i, l) in legs.enumerated() {
            let arrive = t.addingTimeInterval(l.durationS), last = i == legs.count - 1
            let leave = last ? nil : arrive.addingTimeInterval(config.dwellMin * 60)
            rows.append(ScheduleRow(index: i, name: l.to, isDestination: last, arrive: arrive, leave: leave, legDurationS: l.durationS, legDistanceM: l.distanceM))
            t = leave ?? arrive
        }
        self.rows = rows
        arrival = t
        let drive = legs.reduce(0) { $0 + $1.durationS }, stops = config.dwellMin * 60 * Double(max(legs.count - 1, 0)), end = t
        driveS = drive; stopS = stops; distanceM = legs.reduce(0) { $0 + $1.distanceM }
        self.deadline = deadline.map { Self.check(deadline: $0, arrival: end, driveS: drive, stopS: stops, config: config) }
    }

    static func minute(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 60).rounded(.down) * 60) }

    static func check(deadline: Date, arrival: Date, driveS: Double, stopS: Double, config: SolverConfig) -> DeadlineCheck {
        let bufferMin = Int((config.bufferS(driveS: driveS) / 60).rounded(.up))
        let spare = Int((minute(deadline).timeIntervalSince(minute(arrival)) / 60).rounded())
        let status: DeadlineStatus = spare >= bufferMin ? .on_time : spare >= 0 ? .tight : .late
        var better: Date?
        if status != .on_time {
            let want = arrival.addingTimeInterval(Double(bufferMin) * 60).timeIntervalSince1970
            better = Date(timeIntervalSince1970: (want / 300).rounded(.up) * 300)
        }
        return DeadlineCheck(deadline: deadline, arrival: arrival, spareMin: spare, bufferMin: bufferMin, status: status,
                             leaveBy: deadline.addingTimeInterval(-(driveS + stopS + Double(bufferMin) * 60)), achievableDeadline: better)
    }

    /// The departure that arrives `buffer` before the deadline, but never in the past: the solver's rule (`Leave by` with the buffer).
    public static func plannedDeparture(deadline: Date, driveS: Double, stops: Int, now: Date, config: SolverConfig = SolverConfig()) -> Date {
        let stopS = config.dwellMin * 60 * Double(stops)
        return max(now, deadline.addingTimeInterval(-(driveS + stopS + config.bufferS(driveS: driveS))))
    }
}

/// The words the sheet shows, from the check alone (so they are tested without a screen).
public struct ScheduleText {
    public var timeZone: TimeZone, locale: Locale
    public init(timeZone: TimeZone = .current, locale: Locale = .current) { self.timeZone = timeZone; self.locale = locale }

    /// "7:41 PM"; with the day when it is not the day of `now` ("tomorrow 8:00 AM", "Fri, Jan 8 8:00 AM").
    public func clock(_ d: Date, now: Date) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let f = DateFormatter(); f.timeZone = timeZone; f.locale = locale; f.dateStyle = .none; f.timeStyle = .short
        let t = f.string(from: d).replacingOccurrences(of: "\u{202F}", with: " ")
        if cal.isDate(d, inSameDayAs: now) { return t }
        if let tm = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(d, inSameDayAs: tm) { return "tomorrow " + t }
        let g = DateFormatter(); g.timeZone = timeZone; g.locale = locale; g.setLocalizedDateFormatFromTemplate("EEEMMMd")
        return g.string(from: d) + " " + t
    }

    public static func minutes(_ m: Int) -> String { m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min" }

    /// The line under the deadline chip: "Arrive 7:41 PM, 19 min before 8:00 PM", "... only 4 min before ...", "... 12 min after ...".
    public func deadlineLine(_ c: DeadlineCheck, now: Date) -> String {
        let a = clock(c.arrival, now: now), d = clock(c.deadline, now: now)
        switch c.status {
        case .on_time: return "Arrive \(a), \(Self.minutes(c.spareMin)) before \(d)"
        case .tight: return "Arrive \(a), only \(Self.minutes(c.spareMin)) before \(d)"
        case .late: return "Arrive \(a), \(Self.minutes(-c.spareMin)) after \(d)"
        }
    }

    /// What to do about a tight or late trip, plain: nil when it is on time. `leavingNow`: the car is already leaving as early as it can,
    /// so "leave earlier" is not offered.
    public func advice(_ c: DeadlineCheck, stops: Int, leavingNow: Bool, now: Date) -> String? {
        guard c.status != .on_time, let better = c.achievableDeadline else { return nil }
        var ways: [String] = []
        if stops > 0 { ways.append("skip a stop (each costs 5 min and its detour)") }
        if !leavingNow { ways.append("leave earlier") }
        ways.append("aim for \(clock(better, now: now)) instead")
        return ways.count == 1 ? "You could \(ways[0])." : "You could " + ways.dropLast().joined(separator: ", ") + " or " + ways.last! + "."
    }

    /// "Leave by 7:12 PM" for the latest start that keeps the buffer.
    public func leaveBy(_ c: DeadlineCheck, now: Date) -> String { "Leave by \(clock(c.leaveBy, now: now))" }
}
