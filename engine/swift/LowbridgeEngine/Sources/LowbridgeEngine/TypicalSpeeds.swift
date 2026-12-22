// Typical speeds by hour (NAV-3, docs/interfaces/costs.md): how much longer or shorter than at midday a drive takes at a departure time, for town
// streets and for town freeways. The numbers are in `IntersectionParams.day_profile`; they come from public measurements (ml/typical).
import Foundation

/// Time multipliers of town roads relative to midday, in steps of `step` so that nearby departures share one weight table.
public struct TimeOfDay: Hashable {
    static let step = 0.03
    var street: Int, freeway: Int
    public static let midday = TimeOfDay(street: 0, freeway: 0)
    public init(street: Int, freeway: Int) { self.street = street; self.freeway = freeway }
    var streetFactor: Double { 1 + Double(street) * Self.step }
    var freewayFactor: Double { 1 + Double(freeway) * Self.step }
}

/// Travel time by local hour of the start of the hour, relative to midday (24 values each); an empty list means no effect.
public struct DayProfile: Codable, Equatable {
    public var street: [Double], freeway: [Double]
    public init(street: [Double] = [], freeway: [Double] = []) { self.street = street; self.freeway = freeway }
}

extension DayProfile {
    /// United States (ml/typical/us_typical_speeds.json): hours 0 to 23.
    static let us: [String: DayProfile] = [
        "weekday": DayProfile(street: [0.911, 0.911, 0.911, 0.911, 0.911, 0.897, 0.916, 1.02, 1.085, 1.033, 0.977, 0.987, 1.02, 1.032, 1.048, 1.107, 1.199, 1.238, 1.156, 1.026, 0.946, 0.917, 0.911, 0.911],
                   freeway: [0.844, 0.844, 0.844, 0.844, 0.844, 0.883, 0.984, 1.074, 1.088, 1.048, 1.016, 1.001, 0.993, 1.015, 1.087, 1.169, 1.211, 1.204, 1.151, 1.056, 0.96, 0.895, 0.857, 0.844]),
        "weekend": DayProfile(street: [0.941, 0.941, 0.941, 0.941, 0.941, 0.906, 0.835, 0.807, 0.832, 0.873, 0.918, 0.961, 0.994, 1.006, 1.003, 0.997, 0.983, 0.963, 0.952, 0.942, 0.933, 0.934, 0.939, 0.941],
                   freeway: [0.839, 0.839, 0.839, 0.839, 0.839, 0.831, 0.815, 0.819, 0.851, 0.894, 0.945, 0.996, 1.026, 1.036, 1.038, 1.04, 1.049, 1.06, 1.057, 1.028, 0.985, 0.928, 0.866, 0.839]),
    ]
}

extension IntersectionModel {
    /// The multipliers for a trip that leaves at `departure` from `origin` and covers `km` in a straight line: the mean of the profile over the time it takes
    /// (at 70 km/h along the line), so a day's drive that starts in the evening peak is not priced as if the peak lasted all day.
    func timeOfDay(_ departure: Date, lon: Double, km: Double) -> TimeOfDay {
        guard !params.day_profile.isEmpty else { return .midday }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.zone(g.metadata["timezones"] as? [String] ?? [], lon: lon, at: departure)
        let hours = km / 70, n = min(max(Int((hours * 4).rounded(.up)), 1), 96)  // a sample each quarter of an hour
        var s = 0.0, f = 0.0
        for i in 0..<n {
            let c = cal.dateComponents([.weekday, .hour, .minute], from: departure.addingTimeInterval((Double(i) + 0.5) / Double(n) * hours * 3600))
            let weekend = c.weekday! == 1 || c.weekday! == 7
            let p = params.day_profile[weekend ? "weekend" : "weekday"] ?? DayProfile()
            func at(_ v: [Double]) -> Double {  // each value stands for the middle of its hour
                guard v.count == 24 else { return 1 }
                let x = Double(c.hour!) + Double(c.minute!) / 60 - 0.5, a = Int(x.rounded(.down)), t = x - Double(a)
                return v[(a + 24) % 24] * (1 - t) + v[(a + 25) % 24] * t
            }
            s += at(p.street); f += at(p.freeway)
        }
        func q(_ x: Double) -> Int { Int(((x / Double(n) - 1) / TimeOfDay.step).rounded()) }
        return TimeOfDay(street: q(s), freeway: q(f))
    }

    /// The graph's time zone at `lon`: the only one, or (a graph joined from cells of several zones) the one whose standard time fits the longitude best.
    static func zone(_ names: [String], lon: Double, at date: Date) -> TimeZone {
        let z = names.compactMap(TimeZone.init(identifier:))
        func off(_ t: TimeZone) -> Double { abs((Double(t.secondsFromGMT(for: date)) - t.daylightSavingTimeOffset(for: date)) / 3600 - lon / 15) }
        return z.sorted { $0.identifier < $1.identifier }.min { off($0) < off($1) } ?? .current
    }
}
