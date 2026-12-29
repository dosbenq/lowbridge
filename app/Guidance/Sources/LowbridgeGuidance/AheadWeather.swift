import Foundation
import LowbridgeEngine

// Weather and low sun along a route, timed to when the car gets there. The forecast is the US National Weather Service's
// (api.weather.gov); the sun is computed on the phone. Pure values: the network is `ForecastLoader`'s, the words are `AheadText`'s.

/// One hour of the forecast at one place.
public struct ForecastHour: Equatable, Sendable {
    public var start: Date, end: Date
    public var temperature_F: Double?
    public var precipitation: Double          // percent
    public var wind_mph: Double
    public var short: String                  // "Chance Rain Showers"

    public init(start: Date, end: Date, temperature_F: Double?, precipitation: Double, wind_mph: Double, short: String) {
        self.start = start; self.end = end; self.temperature_F = temperature_F; self.precipitation = precipitation
        self.wind_mph = wind_mph; self.short = short
    }
}

/// A warning or advisory in force at a place.
public struct WeatherAlert: Equatable, Sendable {
    public var event: String                  // "Flood Warning"
    public var onset: Date?, ends: Date?

    public init(event: String, onset: Date?, ends: Date?) { self.event = event; self.onset = onset; self.ends = ends }

    /// The kinds that change a drive. Watches and air, marine, heat and fire notices are left out.
    public var matters: Bool {
        guard event.hasSuffix("Warning") || event.hasSuffix("Advisory") else { return false }
        return ["Tornado", "Flood", "Thunderstorm", "Winter", "Ice Storm", "Blizzard", "Snow", "Freezing", "Fog", "Dust", "Wind",
                "Hurricane", "Tropical Storm"].contains { event.contains($0) }
            && !["Coastal", "Lakeshore", "Small Craft", "Lake Wind", "Marine", "Air"].contains { event.contains($0) }
    }
}

public struct PlaceForecast: Equatable, Sendable {
    public var hours: [ForecastHour]
    public var alerts: [WeatherAlert]
    public init(hours: [ForecastHour], alerts: [WeatherAlert]) { self.hours = hours; self.alerts = alerts }

    public func hour(at t: Date) -> ForecastHour? { hours.first { t >= $0.start && t < $0.end } }
}

/// What a forecast hour means for a driver, worst first.
public enum WeatherKind: Int, CaseIterable, Sendable, Comparable {
    case ice, snow, thunderstorm, heavyRain, fog, freezing, wind, rain

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// The wind worth saying: less for a tall vehicle.
    public static func windLimit_mph(tall: Bool) -> Double { tall ? 25 : 35 }

    public static func of(_ h: ForecastHour, tall: Bool) -> [WeatherKind] {
        let s = h.short.lowercased(), p = h.precipitation
        func has(_ words: String...) -> Bool { words.contains { s.contains($0) } }
        var out: [WeatherKind] = []
        if has("freezing rain", "freezing drizzle", "sleet", "ice pellets"), p >= 20 { out.append(.ice) }
        else if has("blizzard") || (has("snow", "flurries") && p >= 30) { out.append(.snow) }
        else if has("thunderstorm", "t-storm"), p >= 40 { out.append(.thunderstorm) }
        else if has("heavy rain"), p >= 40 { out.append(.heavyRain) }
        else if has("rain", "showers", "drizzle"), p >= 50 { out.append(.rain) }
        if has("fog"), !has("freezing fog") { out.append(.fog) }
        if let t = h.temperature_F, t <= 32, has("freezing fog") || (p >= 20 && has("rain", "drizzle", "showers")), !out.contains(.ice), !out.contains(.snow) { out.append(.freezing) }
        if h.wind_mph >= windLimit_mph(tall: tall) { out.append(.wind) }
        return out.sorted()
    }

    /// Overcast or wet enough that a low sun will not be seen.
    public static func hidesSun(_ h: ForecastHour) -> Bool {
        let s = h.short.lowercased()
        return s == "cloudy" || s.contains("fog") || h.precipitation >= 70
    }
}

/// A place to ask the forecast for, and when the car is there.
public struct WeatherSample: Equatable, Sendable {
    public var at_m: Double
    public var point: GeoPoint
}

/// One thing ahead: a warning, a kind of weather, or the sun in the driver's eyes.
public struct AheadEvent: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable { case alert(String), weather(WeatherKind), sun }
    public var kind: Kind
    /// Metres from the route's start where it begins and ends.
    public var from_m: Double, to_m: Double
    /// Seconds of low sun inside the stretch; 0 for weather.
    public var sun_s: Double = 0
    public var id: String { "\(kind)-\(Int(from_m))" }

    /// Alerts first, then the weather worst first, then the sun.
    var rank: Int { switch kind { case .alert: 0; case .weather(let w): 1 + w.rawValue; case .sun: 20 } }
}

public enum AheadWeather {
    /// How far ahead the forecast is looked up, in driving time.
    public static let window_s = 12.0 * 3600
    public static let spacing_m = 40_000.0, maxSamples = 16

    /// Places at fixed distances from the route's start (so a drive asks for the same places again), those from just behind the
    /// car to the end of the window.
    public static func samples(_ t: RouteTimeline, traveled_m: Double) -> [WeatherSample] {
        let end = t.distance(at: t.time(at: traveled_m) + window_s)
        guard end > 0 else { return [] }
        let step = max(spacing_m, end - traveled_m > 0 ? (end - traveled_m) / Double(maxSamples - 2) : 0)
        var at = stride(from: (traveled_m / step).rounded(.down) * step, to: end, by: step).map { $0 }
        if let last = at.last, end - last < 5_000, at.count > 1 { at.removeLast() }
        at.append(end)
        return at.prefix(maxSamples).map { WeatherSample(at_m: $0, point: t.point(at: $0)) }
    }

    /// The alerts and weather along the samples. `forecasts` matches `samples`; nil where none was loaded. `departure` is when the
    /// car is (or was) at the route's start, so `departure + t.time(at:)` is when it is at a place.
    public static func events(_ t: RouteTimeline, samples: [WeatherSample], forecasts: [PlaceForecast?], departure: Date, tall: Bool) -> [AheadEvent] {
        var out: [AheadEvent] = []
        var open: [String: Int] = [:]  // the events still running at the sample before
        for (i, s) in samples.enumerated() {
            var here: [AheadEvent.Kind] = []
            if let f = forecasts.indices.contains(i) ? forecasts[i] : nil {
                let eta = departure.addingTimeInterval(t.time(at: s.at_m))
                if let h = f.hour(at: eta) { here += WeatherKind.of(h, tall: tall).map { .weather($0) } }
                here += f.alerts.filter { a in
                    a.matters && (a.onset.map { $0 <= eta.addingTimeInterval(1800) } ?? true) && (a.ends.map { $0 >= eta.addingTimeInterval(-1800) } ?? true)
                }.map { .alert($0.event) }
            }
            // it starts and ends half way to the neighbouring samples
            let from = i > 0 ? (samples[i - 1].at_m + s.at_m) / 2 : s.at_m
            let to = i + 1 < samples.count ? (s.at_m + samples[i + 1].at_m) / 2 : s.at_m
            var running: [String: Int] = [:]
            for k in here {
                let key = "\(k)"
                if let j = open[key] { out[j].to_m = to; running[key] = j }
                else if running[key] == nil { running[key] = out.count; out.append(AheadEvent(kind: k, from_m: from, to_m: to)) }
            }
            open = running
        }
        return out
    }

    /// Stretches where the low sun is ahead, joined when less than `join_s` apart; under a minute of it is not worth a line.
    /// Where the forecast says the sun is hidden, nothing.
    public static func sun(_ t: RouteTimeline, traveled_m: Double, departure: Date, samples: [WeatherSample] = [], forecasts: [PlaceForecast?] = []) -> [AheadEvent] {
        let join_s = 600.0, least_s = 60.0, step_m = 150.0
        let end = t.distance(at: t.time(at: traveled_m) + window_s)
        var out: [AheadEvent] = []
        var d = traveled_m
        while d < end {
            defer { d += step_m }
            let when = departure.addingTimeInterval(t.time(at: d)), p = t.point(at: d)
            guard let h = t.heading(at: d), SunPosition.inTheEyes(when, latitude: p.latitude, longitude: p.longitude, heading: h) else { continue }
            let near = samples.indices.min { abs(samples[$0].at_m - d) < abs(samples[$1].at_m - d) }
            if let i = near, forecasts.indices.contains(i), let hour = forecasts[i]?.hour(at: when), WeatherKind.hidesSun(hour) { continue }
            let to = min(d + step_m, end), seconds = t.time(at: to) - t.time(at: d)
            if let last = out.indices.last, t.time(at: d) - t.time(at: out[last].to_m) <= join_s {
                out[last].to_m = to; out[last].sun_s += seconds
            } else {
                out.append(AheadEvent(kind: .sun, from_m: d, to_m: to, sun_s: seconds))
            }
        }
        return out.filter { $0.sun_s >= least_s }
    }

    /// The route screen's lines: one per kind (the first time it comes up), the most serious first.
    public static func summary(_ events: [AheadEvent]) -> [AheadEvent] {
        var seen: Set<String> = []
        return events.sorted { $0.from_m < $1.from_m }.filter { seen.insert("\($0.kind)").inserted }
            .sorted { ($0.rank, $0.from_m) < ($1.rank, $1.from_m) }
    }

    /// The one line for the drive: the most serious thing now or within an hour (the sun: within 20 minutes).
    public static func next(_ events: [AheadEvent], _ t: RouteTimeline, traveled_m: Double) -> AheadEvent? {
        let now = t.time(at: traveled_m)
        return events.filter { e in
            e.to_m > traveled_m && t.time(at: max(e.from_m, traveled_m)) - now <= (e.kind == .sun ? 1200 : 3600)
        }.min { ($0.rank, $0.from_m) < ($1.rank, $1.from_m) }
    }
}

/// The words. A forecast is coarse, so times are round and every one is "about".
public enum AheadText {
    public static func title(_ k: AheadEvent.Kind) -> String {
        switch k {
        case .alert(let e): return e
        case .sun: return "Low sun ahead"
        case .weather(let w):
            switch w {
            case .ice: return "Freezing rain or sleet"
            case .snow: return "Snow"
            case .thunderstorm: return "Thunderstorms"
            case .heavyRain: return "Heavy rain"
            case .fog: return "Fog"
            case .freezing: return "Ice possible"
            case .wind: return "Strong wind"
            case .rain: return "Rain"
            }
        }
    }

    public static func symbol(_ k: AheadEvent.Kind) -> String {
        switch k {
        case .alert: return "exclamationmark.triangle.fill"
        case .sun: return "sun.max.fill"
        case .weather(let w):
            switch w {
            case .ice: return "cloud.sleet.fill"
            case .snow: return "cloud.snow.fill"
            case .thunderstorm: return "cloud.bolt.rain.fill"
            case .heavyRain: return "cloud.heavyrain.fill"
            case .fog: return "cloud.fog.fill"
            case .freezing: return "snowflake"
            case .wind: return "wind"
            case .rain: return "cloud.rain.fill"
            }
        }
    }

    /// "about 40 min", "about 1 h 20 min"; to the nearest 5.
    public static func span(_ s: Double) -> String {
        let min = max(Int((s / 300).rounded()) * 5, 5)
        return min < 60 ? "about \(min) min" : min % 60 == 0 ? "about \(min / 60) h" : "about \(min / 60) h \(min % 60) min"
    }

    /// Where on the route: the exit close by, else the road being driven there. nil when the map names neither.
    public static func place(_ maneuvers: [Maneuver], at_m: Double) -> String? {
        var m = 0.0, road: String?, exit: (gap: Double, ref: String)?
        for x in maneuvers {
            if !x.exit_ref.isEmpty, abs(m - at_m) <= 8_000, abs(m - at_m) < exit?.gap ?? .infinity { exit = (abs(m - at_m), x.exit_ref) }
            if m <= at_m, !x.road.isEmpty { road = x.road }
            m += x.distance_m
        }
        if let exit { return "near Exit \(exit.ref)" }
        return road.map { "on \($0)" }
    }

    /// The second half of a line. Before Start: "about 40 min into the drive, near Exit 12". Driving: "in about 40 min, near Exit 12".
    public static func when(_ e: AheadEvent, _ t: RouteTimeline, maneuvers: [Maneuver], traveled_m: Double, driving: Bool) -> String {
        let wait = t.time(at: max(e.from_m, traveled_m)) - t.time(at: traveled_m)
        var out: String
        if wait < 240 { out = driving ? "now" : "from the start" }
        else { out = driving ? "in \(span(wait))" : "\(span(wait)) into the drive" }
        if e.kind == .sun {
            out += e.sun_s >= 240 ? ", for \(span(e.sun_s))" : ", for a few minutes"
        } else if wait >= 240, let p = place(maneuvers, at_m: e.from_m) {
            out += ", " + p
        }
        return out
    }
}
