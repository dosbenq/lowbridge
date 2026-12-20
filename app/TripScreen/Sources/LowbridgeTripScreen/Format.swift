import Foundation

/// Display strings. Hand-rolled (no locale formatters) so the output is the same on every platform, including the Linux test run.
public enum TripFormat {
    public static let metresPerMile = 1609.344

    /// `5 h 20 min`, `45 min`, `6 h`. Rounds to whole minutes.
    public static func duration(seconds: Double) -> String {
        let total = Int((max(0, seconds.isFinite ? seconds : 0) / 60).rounded())
        let h = total / 60, m = total % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    public static func miles(metres: Double) -> String {
        "\(Int((max(0, metres.isFinite ? metres : 0) / metresPerMile).rounded())) mi"
    }

    /// Whole dollars with thousands commas: `$1,234`.
    public static func dollars(_ usd: Double) -> String {
        let v = Int((usd.isFinite ? max(0, usd) : 0).rounded())
        var digits = String(v), out = ""
        while digits.count > 3 { out = "," + digits.suffix(3) + out; digits = String(digits.dropLast(3)) }
        return "$" + digits + out
    }

    /// `$420 to $610` or just `$420` when the band is a single figure.
    public static func dollarRange(low: Double, high: Double) -> String {
        let a = dollars(low), b = dollars(high)
        return a == b ? a : "\(a) to \(b)"
    }
}
