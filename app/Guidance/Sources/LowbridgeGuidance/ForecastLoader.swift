import Foundation

// Asks api.weather.gov about places along a route. Only a point rounded to a tenth of a degree (about 7 miles) is ever sent.
// The network itself is passed in, so the tests run on saved answers.

public actor ForecastLoader {
    public typealias Fetch = @Sendable (URL) async throws -> Data
    public static let host = "api.weather.gov"

    private let fetch: Fetch
    private let now: @Sendable () -> Date
    private var grid: [String: URL] = [:]                               // rounded point → its hourly forecast
    private var hours: [URL: (at: Date, hours: [ForecastHour])] = [:]
    private var alerts: [String: (at: Date, alerts: [WeatherAlert])] = [:]
    static let hoursFresh_s = 1800.0, alertsFresh_s = 600.0, atOnce = 4

    public init(fetch: @escaping Fetch, now: @escaping @Sendable () -> Date = { Date() }) { self.fetch = fetch; self.now = now }

    /// "36.0,-78.9": all that leaves the phone about a place.
    static func key(_ p: GeoPoint) -> String {
        String(format: "%.1f,%.1f", locale: Locale(identifier: "en_US_POSIX"), p.latitude, p.longitude)
    }

    /// A forecast for each point, in order; nil where it could not be had. Points that round to the same place are asked once.
    public func forecasts(_ points: [GeoPoint]) async -> [PlaceForecast?] {
        let keys = points.map(Self.key)
        var unique: [String] = []
        for k in keys where !unique.contains(k) { unique.append(k) }
        var found: [String: PlaceForecast] = [:]
        var i = 0
        while i < unique.count, !Task.isCancelled {
            let batch = unique[i..<min(i + Self.atOnce, unique.count)]
            await withTaskGroup(of: (String, PlaceForecast?).self) { group in
                for k in batch { group.addTask { (k, await self.forecast(k)) } }
                for await (k, f) in group { found[k] = f }
            }
            i += Self.atOnce
            if i <= Self.atOnce && found.isEmpty { break }  // the first batch all failed: no connection, do not try the rest
        }
        return keys.map { found[$0] }
    }

    private func forecast(_ key: String) async -> PlaceForecast? {
        async let a = alerts(key)
        let h = await hourly(key)
        let warnings = await a
        guard let h else { return warnings.isEmpty ? nil : PlaceForecast(hours: [], alerts: warnings) }
        return PlaceForecast(hours: h, alerts: warnings)
    }

    private func hourly(_ key: String) async -> [ForecastHour]? {
        do {
            if grid[key] == nil {
                guard let url = URL(string: "https://\(Self.host)/points/\(key)") else { return nil }
                grid[key] = Self.hourlyURL(try await fetch(url))
            }
            guard let url = grid[key] else { return nil }
            if let c = hours[url], now().timeIntervalSince(c.at) < Self.hoursFresh_s { return c.hours }
            guard let h = Self.hours(try await fetch(url)) else { return hours[url]?.hours }
            hours[url] = (now(), h)
            return h
        } catch {
            return grid[key].flatMap { hours[$0]?.hours }  // no connection: what was loaded before
        }
    }

    private func alerts(_ key: String) async -> [WeatherAlert] {
        if let c = alerts[key], now().timeIntervalSince(c.at) < Self.alertsFresh_s { return c.alerts }
        guard let url = URL(string: "https://\(Self.host)/alerts/active?point=\(key)"),
              let data = try? await fetch(url), let a = Self.alerts(data) else { return alerts[key]?.alerts ?? [] }
        alerts[key] = (now(), a)
        return a
    }

    // MARK: reading the answers

    /// `/points`: the address of the hourly forecast, only if it is the weather service's own.
    static func hourlyURL(_ data: Data) -> URL? {
        struct P: Decodable { struct Props: Decodable { var forecastHourly: String? }; var properties: Props }
        guard let s = (try? JSONDecoder().decode(P.self, from: data))?.properties.forecastHourly,
              let url = URL(string: s), url.scheme == "https", url.host == host else { return nil }
        return url
    }

    static func date(_ s: String?) -> Date? { s.flatMap { ISO8601DateFormatter().date(from: $0) } }

    static func hours(_ data: Data) -> [ForecastHour]? {
        struct F: Decodable {
            struct Value: Decodable { var value: Double? }
            struct Period: Decodable {
                var startTime: String, endTime: String, shortForecast: String
                var temperature: Double?, temperatureUnit: String?, windSpeed: String?
                var probabilityOfPrecipitation: Value?
            }
            struct Props: Decodable { var periods: [Period] }
            var properties: Props
        }
        guard let f = try? JSONDecoder().decode(F.self, from: data) else { return nil }
        return f.properties.periods.compactMap { p in
            guard let start = date(p.startTime), let end = date(p.endTime) else { return nil }
            let t = p.temperature.map { p.temperatureUnit == "C" ? $0 * 9 / 5 + 32 : $0 }
            // "10 mph", "10 to 20 mph": the higher
            let wind = (p.windSpeed ?? "").split(separator: " ").compactMap { Double($0) }.max() ?? 0
            return ForecastHour(start: start, end: end, temperature_F: t, precipitation: p.probabilityOfPrecipitation?.value ?? 0,
                                wind_mph: wind, short: p.shortForecast)
        }
    }

    static func alerts(_ data: Data) -> [WeatherAlert]? {
        struct A: Decodable {
            struct Feature: Decodable {
                struct Props: Decodable { var event: String, onset: String?, ends: String?, expires: String? }
                var properties: Props
            }
            var features: [Feature]
        }
        guard let a = try? JSONDecoder().decode(A.self, from: data) else { return nil }
        return a.features.map { WeatherAlert(event: $0.properties.event, onset: date($0.properties.onset), ends: date($0.properties.ends ?? $0.properties.expires)) }
    }
}
