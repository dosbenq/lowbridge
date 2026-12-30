import Foundation

/// Where the driver usually goes at this time of day, from the drives saved on the phone (interface-next, the Home card).
/// It only ever suggests: nothing routes until it is tapped, and with no saved drives there is nothing to suggest.
public struct UsualDestination: Equatable, Sendable {
    public var end: DriveEnd
    /// How long the past drives there from here took, in whole minutes.
    public var minutes: ClosedRange<Int>
    public var times: Int
}

public enum UsualDestinations {
    static let history_s = 56.0 * 86_400, window_s = 90.0 * 60
    static let same_m = 150.0, fromHere_m = 1_000.0, alreadyThere_m = 500.0, enough = 3

    /// The place driven to at least three times in eight weeks, from near `here`, within 90 minutes of this time of day, on
    /// the same kind of day (weekday or weekend). `skip` is what already has a card of its own (Home, Work).
    public static func suggest(_ drives: [DriveRecord], now: Double, here: (lat: Double, lon: Double), skip: [(lat: Double, lon: Double)],
                               calendar: Calendar = .current) -> UsualDestination? {
        let today = Date(timeIntervalSince1970: now)
        let weekend = calendar.isDateInWeekend(today)
        func timeOfDay(_ t: Double) -> Double {
            let d = Date(timeIntervalSince1970: t)
            return d.timeIntervalSince(calendar.startOfDay(for: d))
        }
        let nowOfDay = timeOfDay(now)
        let fits = drives.filter { d in
            guard now - d.start <= history_s, d.start <= now, calendar.isDateInWeekend(Date(timeIntervalSince1970: d.start)) == weekend else { return false }
            let gap = abs(timeOfDay(d.start) - nowOfDay)
            return min(gap, 86_400 - gap) <= window_s && metres(d.from.lat, d.from.lon, here.lat, here.lon) <= fromHere_m
        }.sorted { $0.start > $1.start }
        var groups: [[DriveRecord]] = []
        for d in fits {
            if let i = groups.firstIndex(where: { metres($0[0].to.lat, $0[0].to.lon, d.to.lat, d.to.lon) <= same_m }) { groups[i].append(d) }
            else { groups.append([d]) }
        }
        let best = groups.filter { g in
            let end = g[0].to
            return g.count >= enough && g.contains { $0.to.name != nil }
                && metres(end.lat, end.lon, here.lat, here.lon) > alreadyThere_m
                && !skip.contains { metres($0.lat, $0.lon, end.lat, end.lon) <= same_m }
        }.max { $0.count < $1.count }
        guard let best, let newest = best.first(where: { $0.to.name != nil }) else { return nil }
        let took = best.map { max(1, Int(($0.driving_s / 60).rounded())) }.sorted()
        return UsualDestination(end: newest.to, minutes: took[0]...took[took.count - 1], times: best.count)
    }

    static func metres(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let x = (lon2 - lon1) * .pi / 180 * cos((lat1 + lat2) / 2 * .pi / 180), y = (lat2 - lat1) * .pi / 180
        return (x * x + y * y).squareRoot() * 6_371_000
    }
}
