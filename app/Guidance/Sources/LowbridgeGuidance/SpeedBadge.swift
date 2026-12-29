import Foundation

/// The speed badge (LB-040): the driver's speed, the speed-limit sign to draw beside it where the limit is known, and whether
/// the driver is over it. Pure logic; the view (`SpeedLimitBadge` in the app) only draws what this says.
public struct SpeedBadge: Equatable {
    public enum Style: Equatable { case usRectangle, euCircle }

    public var style: Style
    public var limit: Int?           // nil where no limit is known: no sign, and nothing is ever "over"
    public var unit: String          // "mph" or "km/h", as posted
    public var conditional: Bool     // a maxspeed:conditional rule (a timed or school-hours limit) is in force
    public var speed: Int?           // current GPS speed in `unit`, rounded; nil when the GPS has none
    public var over: Bool            // speed is above the limit by more than the margin
    public var inferred = false      // no sign is mapped here: the last limit of this road, carried forward (drawn lighter)

    /// US and Canada draw the white rectangle; every other country, the red-ringed circle (Europe, India).
    public static func style(country: String) -> Style {
        ["US", "CA"].contains(country.uppercased()) ? .usRectangle : .euCircle
    }

    /// An unknown limit is never guessed: the badge is then the speed alone. A negative GPS speed (CoreLocation: unknown)
    /// gives no speed, and with neither a limit nor a speed there is no badge (nil). `margin` is in the limit's unit; the
    /// badge turns "over" when `speed > limit + margin`.
    public static func make(value: Int?, unit: String?, conditional: Bool, country: String, speed_mps: Double?, margin: Int, inferred: Bool = false) -> SpeedBadge? {
        let limit = value.flatMap { $0 > 0 ? $0 : nil }
        let unit = unit ?? (["US", "GB", "LR", "MM"].contains(country.uppercased()) ? "mph" : "km/h")
        let perMps = unit == "mph" ? 2.236936 : 3.6
        let speed = speed_mps.flatMap { $0 >= 0 ? Int(($0 * perMps).rounded()) : nil }
        guard limit != nil || speed != nil else { return nil }
        let over = limit.flatMap { l in speed.map { $0 > l + max(margin, 0) } } ?? false
        return SpeedBadge(style: style(country: country), limit: limit, unit: unit, conditional: limit != nil && conditional,
                          speed: speed, over: over, inferred: limit != nil && inferred)
    }

    /// The GPS has gone: the last speed is no longer the car's. The sign stays; with no sign there is nothing left to draw.
    public func withoutSpeed() -> SpeedBadge? {
        guard limit != nil else { return nil }
        var b = self
        b.speed = nil; b.over = false
        return b
    }
}
