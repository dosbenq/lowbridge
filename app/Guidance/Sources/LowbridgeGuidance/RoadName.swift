import Foundation

/// A long road name as a street sign writes it, so that the driving header keeps it to two lines and leaves the map alone.
/// Nothing a driver would match to a sign is dropped. A name that fits stays spelled out, and the voice always says it in full.
public enum RoadName {
    /// About what two lines of the header hold at full size.
    public static let spelledOutUpTo = 30

    /// People's names as the signs carry them.
    private static let asSigned = [("Jean Baptiste Point DuSable", "DuSable"), ("Jean Baptiste Point du Sable", "DuSable"),
                                   ("Martin Luther King Junior", "MLK Jr"), ("Martin Luther King Jr.", "MLK Jr"), ("Martin Luther King Jr", "MLK Jr"),
                                   ("Martin Luther King", "MLK"), ("John Fitzgerald Kennedy", "JFK")]
    private static let kinds = ["Street": "St", "Drive": "Dr", "Avenue": "Ave", "Boulevard": "Blvd", "Road": "Rd", "Parkway": "Pkwy",
                                "Highway": "Hwy", "Expressway": "Expy", "Freeway": "Fwy", "Turnpike": "Tpke", "Lane": "Ln", "Court": "Ct",
                                "Place": "Pl", "Circle": "Cir", "Terrace": "Ter", "Trail": "Trl"]
    private static let ways = ["North": "N", "South": "S", "East": "E", "West": "W",
                               "Northeast": "NE", "Northwest": "NW", "Southeast": "SE", "Southwest": "SW"]

    public static func onCard(_ name: String) -> String {
        guard name.count > spelledOutUpTo else { return name }
        return name.components(separatedBy: " / ").map(signed).joined(separator: " / ")
    }

    private static func signed(_ name: String) -> String {
        var text = name
        for (long, short) in asSigned { text = text.replacingOccurrences(of: long, with: short) }
        var words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return name }
        // The direction after the name, then the kind of road before it, then the direction in front of it.
        var end = words.count - 1
        if let way = ways[words[end]], end >= 2 { words[end] = way; end -= 1 }
        if end >= 1, let kind = kinds[words[end]] { words[end] = kind }
        // Not where the direction is the name itself: "South Street", "North Carolina Highway 54".
        if words.count > 2, let way = ways[words[0]], !["Carolina", "Dakota", "Virginia"].contains(words[1]), kinds[words[1]] == nil { words[0] = way }
        if words.count > 1, words[0] == "Saint" { words[0] = "St" }
        return words.map { $0 == "Junior" ? "Jr" : $0 == "Memorial" ? "Mem" : $0 }.joined(separator: " ")
    }
}
