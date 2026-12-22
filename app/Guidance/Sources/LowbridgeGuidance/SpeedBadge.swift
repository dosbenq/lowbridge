import Foundation

/// The speed-limit badge (LB-040): which sign to draw, and whether the driver is over the limit. Pure logic; the view
/// (`SpeedLimitBadge` in the app) only draws what this says.
public struct SpeedBadge: Equatable {
    public enum Style: Equatable { case usRectangle, euCircle }

    public var style: Style
    public var limit: Int
    public var unit: String          // "mph" or "km/h", as posted
    public var conditional: Bool     // a maxspeed:conditional rule (a timed or school-hours limit) is in force
    public var speed: Int?           // current GPS speed in `unit`, rounded; nil when the GPS has none
    public var over: Bool            // speed is above the limit by more than the margin
    public var inferred = false      // no sign is mapped here: the last limit of this road, carried forward (drawn lighter)

    /// US and Canada draw the white rectangle; every other country, the red-ringed circle (Europe, India).
    public static func style(country: String) -> Style {
        ["US", "CA"].contains(country.uppercased()) ? .usRectangle : .euCircle
    }

    /// nil when the limit is unknown: nothing is drawn, nothing is guessed. A negative GPS speed (CoreLocation: unknown)
    /// gives no speed. `margin` is in the limit's unit; the badge turns "over" when `speed > limit + margin`.
    public static func make(value: Int?, unit: String?, conditional: Bool, country: String, speed_mps: Double?, margin: Int, inferred: Bool = false) -> SpeedBadge? {
        guard let value, value > 0 else { return nil }
        let unit = unit ?? (["US", "GB", "LR", "MM"].contains(country.uppercased()) ? "mph" : "km/h")
        let perMps = unit == "mph" ? 2.236936 : 3.6
        let speed = speed_mps.flatMap { $0 >= 0 ? Int(($0 * perMps).rounded()) : nil }
        return SpeedBadge(style: style(country: country), limit: value, unit: unit, conditional: conditional, speed: speed,
                          over: speed.map { $0 > value + max(margin, 0) } ?? false, inferred: inferred)
    }
}
