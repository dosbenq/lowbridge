import Foundation

/// A calendar day with no time zone, written as YYYY-MM-DD in links.
public struct StayDay: Equatable, Comparable {
    public let year: Int
    public let month: Int
    public let day: Int

    /// nil unless the date exists in the Gregorian calendar (e.g. Feb 30 is rejected).
    public init?(year: Int, month: Int, day: Int) {
        guard (1...12).contains(month), day >= 1, day <= StayDay.daysIn(year: year, month: month) else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    public var iso: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func < (a: StayDay, b: StayDay) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }

    static func daysIn(year: Int, month: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }
}

/// Check-in and check-out days; check-out must be after check-in.
public struct StayDates: Equatable {
    public let checkIn: StayDay
    public let checkOut: StayDay

    public init?(checkIn: StayDay, checkOut: StayDay) {
        guard checkIn < checkOut else { return nil }
        self.checkIn = checkIn
        self.checkOut = checkOut
    }
}

/// Where to search: a coordinate, or a place name typed by the user.
public enum StayPlace: Equatable {
    case coordinate(lat: Double, lon: Double)
    case name(String)
}

/// Booking providers with a deep-link template. Templates are not verified against live sites (no browsing was done);
/// their parameter names are the ones each site is believed to use. Check them before shipping a link.
public enum BookingProvider: String, CaseIterable {
    case booking, airbnb, hotels, hipcamp, recreationGov

    public var host: String {
        switch self {
        case .booking: return "www.booking.com"
        case .airbnb: return "www.airbnb.com"
        case .hotels: return "www.hotels.com"
        case .hipcamp: return "www.hipcamp.com"
        case .recreationGov: return "www.recreation.gov"
        }
    }
}

/// Builds search URLs for each provider. Pure string work: no network, no affiliate ids, every value percent-encoded.
public enum BookingLinks {
    /// The search URL for a provider, or nil if the place is invalid (empty name, or coordinates out of range).
    public static func url(for provider: BookingProvider, place: StayPlace, dates: StayDates) -> URL? {
        guard let placeText = validated(place) else { return nil }
        let ci = dates.checkIn.iso
        let co = dates.checkOut.iso
        var path = "/search"
        var query: [(String, String)]

        switch (provider, place) {
        case (.booking, .coordinate(let lat, let lon)):
            path = "/searchresults.html"
            query = [("latitude", num(lat)), ("longitude", num(lon))]
        case (.booking, .name):
            path = "/searchresults.html"
            query = [("ss", placeText)]
        case (.airbnb, _):
            path = "/s/homes"
            query = [("query", placeText)]
        case (.hotels, .coordinate(let lat, let lon)):
            path = "/Hotel-Search"
            query = [("latLong", "\(num(lat)),\(num(lon))")]
        case (.hotels, .name):
            path = "/Hotel-Search"
            query = [("destination", placeText)]
        case (.hipcamp, _):
            path = "/search"
            query = [("query", placeText)]
        case (.recreationGov, _):
            path = "/search"
            query = [("q", placeText)]
        }

        switch provider {
        case .booking: query += [("checkin", ci), ("checkout", co)]
        case .airbnb: query += [("checkin", ci), ("checkout", co)]
        case .hotels: query += [("startDate", ci), ("endDate", co)]
        case .hipcamp: query += [("check_in", ci), ("check_out", co)]
        case .recreationGov: query += [("arrive", ci), ("depart", co)]
        }

        let qs = query.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
        return URL(string: "https://\(provider.host)\(path)?\(qs)")
    }

    /// One URL per provider, in `BookingProvider.allCases` order. Empty if the place is invalid.
    public static func all(place: StayPlace, dates: StayDates) -> [(BookingProvider, URL)] {
        BookingProvider.allCases.compactMap { p in url(for: p, place: place, dates: dates).map { (p, $0) } }
    }

    /// Percent-encodes everything except RFC 3986 unreserved characters (A-Z a-z 0-9 - . _ ~), so spaces become %20.
    public static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func validated(_ place: StayPlace) -> String? {
        switch place {
        case .coordinate(let lat, let lon):
            guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
            return "\(num(lat)),\(num(lon))"
        case .name(let name):
            let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
    }

    private static func num(_ d: Double) -> String {
        String(format: "%.5f", d)
    }
}
