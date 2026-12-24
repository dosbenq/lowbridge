import Foundation

/// A saved place that can be asked for by name (Siri, "drive to ..."): Home, Work or a favourite. Recents are not offered.
public struct SavedDestination: Equatable, Identifiable {
    public static let homeID = "home", workID = "work"
    /// "home", "work", or the favourite's `Place.id`.
    public var id: String
    /// What it is called out loud: "Home", "Work" or the favourite's name.
    public var name: String
    public var place: Place
    public init(id: String, name: String, place: Place) { self.id = id; self.name = name; self.place = place }
}

extension Places {
    /// Home, Work, then the favourites.
    public var savedDestinations: [SavedDestination] {
        var r: [SavedDestination] = []
        if let h = home { r.append(SavedDestination(id: SavedDestination.homeID, name: "Home", place: h)) }
        if let w = work { r.append(SavedDestination(id: SavedDestination.workID, name: "Work", place: w)) }
        r += favourites.map { SavedDestination(id: $0.id, name: $0.name, place: $0) }
        return r
    }

    public func savedDestination(id: String) -> SavedDestination? { savedDestinations.first { $0.id == id } }

    /// The saved places a spoken name means, best first; more than one only when they are about equally close.
    /// "home" and "work" mean only the saved Home and Work: with none saved they match nothing, never "Home Depot".
    /// `similarity` (0...1) is the voice planner's name comparison (`PlaceResolver.similarity`). A wrong destination is worse
    /// than asking again, so the bar is higher than the planner's.
    public func savedDestinations(matching spoken: String, minimum: Double = 0.65, similarity: (_ spoken: String, _ name: String) -> Double) -> [SavedDestination] {
        let said = Self.spokenKey(spoken)
        guard !said.isEmpty else { return [] }
        let all = savedDestinations
        if ["home", "house"].contains(said) { return all.filter { $0.id == SavedDestination.homeID } }
        if ["work", "office"].contains(said) { return all.filter { $0.id == SavedDestination.workID } }
        let exact = all.filter { Self.spokenKey($0.name) == said }
        if !exact.isEmpty { return exact }
        let scored = all.filter { $0.id != SavedDestination.homeID && $0.id != SavedDestination.workID }
            .map { (destination: $0, score: similarity(said, $0.name)) }
            .filter { $0.score >= minimum }
            .sorted { $0.score > $1.score }
        guard let best = scored.first?.score else { return [] }
        return scored.filter { $0.score >= best - 0.05 }.map(\.destination)
    }

    /// Lowercased words without punctuation and without a leading "my" or "the".
    static func spokenKey(_ s: String) -> String {
        var words = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        while words.count > 1, words[0] == "my" || words[0] == "the" { words.removeFirst() }
        return words.joined(separator: " ")
    }
}
