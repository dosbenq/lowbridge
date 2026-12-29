import Foundation

/// What the saved drives add up to. A drive marked "I wasn't driving" counts nowhere.
public enum DriveStats {
    public static let metresPerMile = 1609.344

    public struct Totals: Equatable, Sendable {
        public var drives = 0
        public var distance_m = 0.0, driving_s = 0.0, slow_s = 0.0, over_s = 0.0, limitKnown_s = 0.0
        public init() {}
        public mutating func add(_ r: DriveRecord) {
            drives += 1; distance_m += r.distance_m; driving_s += r.driving_s; slow_s += r.slow_s; over_s += r.over_s; limitKnown_s += r.limitKnown_s
        }
    }

    public static func counted(_ drives: [DriveRecord]) -> [DriveRecord] { drives.filter { $0.purpose != .notDriving } }

    /// Drives that started in `[from, to)`.
    public static func totals(_ drives: [DriveRecord], from: Date, to: Date, purpose: DrivePurpose? = nil) -> Totals {
        var t = Totals()
        for r in counted(drives) where r.start >= from.timeIntervalSince1970 && r.start < to.timeIntervalSince1970 && (purpose == nil || r.purpose == purpose) { t.add(r) }
        return t
    }

    public struct Week: Equatable, Identifiable, Sendable {
        public var start: Date
        public var totals: Totals
        public var id: Date { start }
    }

    /// The last `count` calendar weeks, oldest first, the current one last; a week with no drive is there with zeros.
    public static func weeks(_ drives: [DriveRecord], count: Int, now: Date, calendar: Calendar) -> [Week] {
        guard let this = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return [] }
        return (0..<count).reversed().compactMap { back in
            guard let a = calendar.date(byAdding: .weekOfYear, value: -back, to: this),
                  let b = calendar.date(byAdding: .weekOfYear, value: 1, to: a) else { return nil }
            return Week(start: a, totals: totals(drives, from: a, to: b))
        }
    }

    /// The usual time of one commute direction.
    public struct Commute: Equatable, Sendable {
        public var toWork: Bool
        public var drives: Int
        public var typical_s: Double          // the median
        public var low_s: Double, high_s: Double  // half the drives fall between these
    }

    public static let commuteMinDrives = 3, commuteWindow = 30

    /// From the newest `commuteWindow` drives between Home and Work each way, once there are `commuteMinDrives` of them.
    public static func commutes(_ drives: [DriveRecord]) -> [Commute] {
        [true, false].compactMap { toWork in
            let times = counted(drives)
                .filter { $0.purpose == .commute && $0.from.saved == (toWork ? "home" : "work") && $0.to.saved == (toWork ? "work" : "home") }
                .sorted { $0.start > $1.start }.prefix(commuteWindow)
                .map(\.driving_s).sorted()
            guard times.count >= commuteMinDrives else { return nil }
            return Commute(toWork: toWork, drives: times.count, typical_s: quantile(times, 0.5), low_s: quantile(times, 0.25), high_s: quantile(times, 0.75))
        }
    }

    static func quantile(_ sorted: [Double], _ q: Double) -> Double {
        guard let first = sorted.first else { return 0 }
        guard sorted.count > 1 else { return first }
        let x = q * Double(sorted.count - 1), i = Int(x), f = x - Double(i)
        return i + 1 < sorted.count ? sorted[i] + (sorted[i + 1] - sorted[i]) * f : sorted[i]
    }

    /// Fuel cost in dollars from the driver's own miles per gallon and price per gallon; nil until both are given.
    public static func fuelUSD(distance_m: Double, mpg: Double, pricePerGallon: Double) -> Double? {
        guard mpg > 0, pricePerGallon > 0, mpg.isFinite, pricePerGallon.isFinite else { return nil }
        return distance_m / metresPerMile / mpg * pricePerGallon
    }

    /// A spreadsheet of drives, oldest first: what a mileage claim asks for.
    public static func csv(_ drives: [DriveRecord], timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        let t = DateFormatter()
        t.locale = f.locale; t.timeZone = timeZone; t.dateFormat = "HH:mm"
        var out = "Date,Left,Arrived,From,To,Miles,Minutes driving,Purpose\n"
        for r in counted(drives).sorted(by: { $0.start < $1.start }) {
            let a = Date(timeIntervalSince1970: r.start), b = Date(timeIntervalSince1970: r.end)
            out += [f.string(from: a), t.string(from: a), t.string(from: b), field(r.from.name ?? ""), field(r.to.name ?? ""),
                    String(format: "%.1f", r.distance_m / metresPerMile), "\(Int((r.driving_s / 60).rounded()))", r.purpose.title].joined(separator: ",") + "\n"
        }
        return out
    }

    /// Quoted as CSV needs; a leading =, +, - or @ is defused, so a place name is never run as a formula.
    static func field(_ s: String) -> String {
        var v = s
        if let c = v.first, "=+-@".contains(c) { v = "'" + v }
        return v.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) ? "\"" + v.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : v
    }
}
