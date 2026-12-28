import Foundation

/// ND-1: how much coaching the driver wants (Settings). Proficient is the default and changes nothing.
public enum DriverLevel: String, CaseIterable, Equatable {
    case proficient, newToUS, beginner
    public var title: String { switch self { case .proficient: "Proficient"; case .newToUS: "New to US driving"; case .beginner: "Beginner" } }
    public var blurb: String {
        switch self {
        case .proficient: "No coaching sounds or cards. Lane tips and a short \u{201C}Look for\u{201D} line on screen."
        case .newToUS: "I can drive, but not in the US. Reminders only for what is different here: right on red, all-way stops, left turns on a green light."
        case .beginner: "I am learning to drive. Sounds, short lines and picture cards at every turn and sign: what to do, then where to look. Plus a look at the tricky parts before and after a drive."
        }
    }
    public var coaches: Bool { self != .proficient }
}

/// Where the rules differ. What is said and shown is in CoachScript.swift, when in MomentCoach.swift.
public enum Coaching {
    /// A coarse outline of the five boroughs, running down the middle of the Hudson and the Arthur Kill. Right on red is
    /// banned in New York City (NY VTL 1111) but not in its suburbs or in New Jersey. A turn within a few hundred meters of the
    /// border can be misjudged. This is a stand-in: a person should replace it with the real city boundary before release.
    static let nycOutline: [(lon: Double, lat: Double)] = rawOutline.map { v in  // pushed about 1 km outward: near the edge a driver hears the stricter rule
        let dx = v.lon - centre.lon, dy = v.lat - centre.lat, n = (dx * dx + dy * dy).squareRoot()
        return (v.lon + dx / n * 0.012, v.lat + dy / n * 0.012)
    }
    static let centre = (lon: -73.97, lat: 40.73)
    static let rawOutline: [(lon: Double, lat: Double)] = [
        (-74.255, 40.495), (-74.12, 40.50), (-74.04, 40.56), (-73.99, 40.565), (-73.93, 40.575), (-73.85, 40.575), (-73.76, 40.585),
        (-73.70, 40.59), (-73.69, 40.72), (-73.72, 40.76), (-73.73, 40.79), (-73.76, 40.83), (-73.77, 40.89), (-73.82, 40.915),
        (-73.90, 40.915), (-73.93, 40.905), (-73.945, 40.87), (-73.965, 40.83), (-73.985, 40.78), (-74.005, 40.735), (-74.03, 40.70),
        (-74.07, 40.685), (-74.09, 40.65), (-74.15, 40.645), (-74.20, 40.645), (-74.215, 40.58),
    ]

    public static func inNewYorkCity(latitude y: Double, longitude x: Double) -> Bool {
        var inside = false, j = nycOutline.count - 1
        for i in nycOutline.indices {
            let a = nycOutline[i], b = nycOutline[j]
            if (a.lat > y) != (b.lat > y), x < (b.lon - a.lon) * (y - a.lat) / (b.lat - a.lat) + a.lon { inside.toggle() }
            j = i
        }
        return inside
    }
}
