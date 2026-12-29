import Foundation

// Where the sun is, worked out on the phone (the Astronomical Almanac's low-precision formulas, good to a fraction of a degree
// for this century). Used for the "low sun ahead" warning; nothing is sent anywhere.

public enum SunPosition {
    /// Degrees: `azimuth` clockwise from north, `elevation` above the horizon (negative: below it).
    public static func at(_ date: Date, latitude: Double, longitude: Double) -> (azimuth: Double, elevation: Double) {
        let rad = Double.pi / 180
        let d = date.timeIntervalSince1970 / 86400 + 2440587.5 - 2451545.0  // days since noon, 1 January 2000
        let g = (357.529 + 0.98560028 * d) * rad                            // mean anomaly
        let q = 280.459 + 0.98564736 * d                                    // mean longitude, degrees
        let l = (q + 1.915 * sin(g) + 0.020 * sin(2 * g)) * rad             // ecliptic longitude
        let e = (23.439 - 0.00000036 * d) * rad                             // tilt of the earth's axis
        let ra = atan2(cos(e) * sin(l), cos(l)) / rad, dec = asin(sin(e) * sin(l))
        let sidereal = (18.697374558 + 24.06570982441908 * d).truncatingRemainder(dividingBy: 24) * 15
        let h = (sidereal + longitude - ra) * rad                           // hour angle: negative before noon
        let lat = latitude * rad
        let elevation = asin(sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(h))
        let azimuth = atan2(-sin(h), tan(dec) * cos(lat) - sin(lat) * cos(h)) / rad
        return ((azimuth + 360).truncatingRemainder(dividingBy: 360), elevation / rad)
    }

    /// Low enough to be in the driver's eyes, and ahead: within `halfAngle` of the way the car is heading.
    public static func inTheEyes(_ date: Date, latitude: Double, longitude: Double, heading: Double) -> Bool {
        let sun = at(date, latitude: latitude, longitude: longitude)
        guard sun.elevation > -0.5, sun.elevation < lowSun_deg else { return false }
        let off = abs((sun.azimuth - heading + 540).truncatingRemainder(dividingBy: 360) - 180)
        return off <= halfAngle_deg
    }

    public static let lowSun_deg = 12.0, halfAngle_deg = 20.0
}
