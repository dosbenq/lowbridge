import Foundation

/// The message a driver sends to say when they will get there. It is plain text for the iPhone's share sheet: the app has no server and
/// follows nobody, so the words give one time as it stands when the driver taps, and promise no update. Nothing is sent by the app itself.
public enum ArrivalShare {
    /// Where the message says the driver is going. Home and Work are said as such, so that sharing a time never puts their address in a message.
    public enum Destination: Equatable, Sendable {
        case home, work, place(String), unnamed

        /// Names the app shows for a point that has none (PlaceCard, RouteModel+Trip): they mean nothing to the person reading.
        static let placeholders: Set<String> = ["Dropped pin", "Road", "Building", "Destination", "Your car"]

        public init(name: String?, isHome: Bool = false, isWork: Bool = false) {
            let n = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if isHome { self = .home }
            else if isWork { self = .work }
            else if n.isEmpty || Self.placeholders.contains(n) { self = .unnamed }
            else { self = .place(n) }
        }
    }

    /// A drive with this long still to go may end in another time zone, so the time says which zone it is in.
    static let zoneFrom_s = 2.0 * 3600

    /// `departure`: nil once driving. Before the drive it is when the driver would leave, and the message says that it depends on it.
    public static func message(to destination: Destination, arrival: Date, departure: Date? = nil, now: Date,
                               calendar: Calendar = .current, locale: Locale = .current) -> String {
        let zone = arrival.timeIntervalSince(departure ?? now) >= zoneFrom_s
        func time(_ d: Date, zone: Bool) -> String {
            var f = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
            // another day says which one; a week or more ahead, a weekday alone would be read as this week's
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
            if days != 0 { f = abs(days) < 7 ? f.weekday(.abbreviated) : f.month(.abbreviated).day() }
            if zone { f = f.timeZone() }
            return d.formatted(f)
        }
        let at = time(arrival, zone: zone)
        let to: String? = switch destination {
            case .home: "home"
            case .work: "to work"
            case .place(let n): "to \(n)"
            case .unnamed: nil
        }
        guard let departure else {
            return (to.map { "I'm driving \($0)." } ?? "I'm on my way.") + " I expect to arrive around \(at)."
        }
        let end = to.map { "get \($0)" } ?? "arrive"
        return "I plan to leave at \(time(departure, zone: false)) and \(end) around \(at)."
    }
}
