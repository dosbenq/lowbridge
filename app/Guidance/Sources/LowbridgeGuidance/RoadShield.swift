import Foundation

/// The highway shields the driving header shows beside the road it names (the Inlay design), from the road's ref in the route: the same
/// three families the map draws (Interstate, US route, state route), and only in the US.
public struct RoadShield: Equatable {
    public enum Family: String { case interstate, us, state }
    public var family: Family
    public var number: String

    public init(_ family: Family, _ number: String) { self.family = family; self.number = number }

    private static let states: Set<String> = ["AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY",
        "LA", "ME", "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA", "RI", "SC",
        "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY"]
    public static let most = 2

    /// `ref`: the road's refs ("I 40;I 85"); `destinationRef`: what the sign says where the road itself has none ("US 70 East" at an
    /// exit). A ref with another word on it (Business, Truck, Bypass) gets none: its plain shield would name the main route.
    public static func from(ref: String, destinationRef: String, country: String) -> [RoadShield] {
        guard country.uppercased() == "US" else { return [] }
        let text = ref.isEmpty ? destinationRef : ref
        var out: [RoadShield] = []
        for one in text.split(separator: ";") {
            var words = one.split(separator: " ").map(String.init)
            if words.count == 3, ["North", "South", "East", "West"].contains(words[2]) { words.removeLast() }
            guard words.count == 2, (1...5).contains(words[1].count), words[1].first?.isNumber == true,
                  words[1].allSatisfy({ $0.isNumber || $0.isUppercase }) else { continue }
            let family: Family? = words[0] == "I" ? .interstate : words[0] == "US" ? .us : states.contains(words[0]) ? .state : nil
            guard let family else { continue }
            let shield = RoadShield(family, words[1])
            if !out.contains(shield), out.count < most { out.append(shield) }
        }
        return out
    }
}
