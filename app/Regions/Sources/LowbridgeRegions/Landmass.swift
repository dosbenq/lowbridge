import Foundation

/// NAV-8: which landmass a point is on, only to word "no road connects these two places" for Alaska, Hawaii and the territories.
/// Boxes are coarse on purpose (the router decides whether a road exists; this only names the places in the message).
public enum Landmass: String, Sendable {
    case lower48, alaska, hawaii, puertoRico, virginIslands

    public static func of(lat: Double, lon: Double) -> Landmass? {
        if lat >= 18.8 && lat <= 22.4 && lon >= -160.6 && lon <= -154.6 { return .hawaii }
        if lat >= 17.6 && lat <= 18.6 && lon >= -67.4 && lon <= -65.1 { return .puertoRico }
        if lat >= 17.6 && lat <= 18.5 && lon > -65.1 && lon <= -64.5 { return .virginIslands }
        if lat >= 51.0 && lat <= 71.6 && (lon <= -129.0 || lon >= 172.0) { return .alaska }
        if lat >= 24.3 && lat <= 49.5 && lon >= -125.0 && lon <= -66.5 { return .lower48 }
        return nil
    }

    var name: String {
        switch self {
        case .lower48: "the lower 48"
        case .alaska: "Alaska"
        case .hawaii: "Hawaii"
        case .puertoRico: "Puerto Rico"
        case .virginIslands: "the US Virgin Islands"
        }
    }

    /// A sentence for a trip between two different landmasses, nil when both ends are on the same one (or unknown).
    public static func noRoadNote(from a: (Double, Double), to b: (Double, Double)) -> String? {
        guard let x = of(lat: a.0, lon: a.1), let y = of(lat: b.0, lon: b.1), x != y else { return nil }
        let pair = Set([x, y])
        if pair == [.alaska, .lower48] {
            return "Alaska and the lower 48 are only linked by road through Canada, and Lowbridge covers United States roads only. Plan the two parts as separate trips."
        }
        return "There is no road between \(x.name) and \(y.name) (islands, or a sea crossing). Plan the parts as separate trips."
    }
}
