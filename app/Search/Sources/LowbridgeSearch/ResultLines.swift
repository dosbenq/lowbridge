import Foundation

/// Second display line for each result of one list (LB-128). Additive API: the index and `SearchResult` are unchanged.
///
/// The line is the town or nearest place (`context`, e.g. "Durham 27701"). Results that share a name (ignoring case)
/// and would still show the same line are told apart, in order, by their kind ("Church" is not a "Street"), then
/// the distance from `focus` (when the query had one), then rounded coordinates. Two entries at the very same spot
/// may read the same; a map ID is never shown.
extension SearchResult {
    public var kindLabel: String {
        switch kind { case .address: return "Address"; case .street: return "Street"; case .place: return "Place"; case .poi: return "Point of interest" }
    }

    /// Distance in US miles ("0.4 mi", "12 mi") or nil without `focus`.
    public var distanceLabel: String? {
        guard let m = distanceM else { return nil }
        let mi = m / 1609.344
        return mi < 10 ? String(format: "%.1f mi", mi) : String(format: "%.0f mi", mi)
    }
}

public enum ResultLines {
    /// Display line for every result, in the order given. Never empty: with no context the kind label is used.
    public static func secondaryLines(for results: [SearchResult]) -> [String] {
        let base = results.map { r -> String in
            let c = r.context.trimmingCharacters(in: .whitespaces)
            return c.isEmpty ? r.kindLabel : c
        }
        var lines = base
        var groups: [String: [Int]] = [:]
        for (i, r) in results.enumerated() { groups[r.name.lowercased().trimmingCharacters(in: .whitespaces), default: []].append(i) }
        // Each step refines only the rows that still collide inside a name group.
        let steps: [(SearchResult) -> String?] = [
            { $0.context.isEmpty ? nil : $0.kindLabel },
            { $0.distanceLabel },
            { String(format: "%.3f, %.3f", $0.location.lat, $0.location.lon) },  // never the map's own ID: it means nothing to a driver
        ]
        for idxs in groups.values where idxs.count > 1 {
            for step in steps {
                var byLine: [String: [Int]] = [:]
                for i in idxs { byLine[lines[i], default: []].append(i) }
                for clash in byLine.values where clash.count > 1 {
                    // Extend only when it separates at least two of them; otherwise leave for the next step.
                    let ext = clash.map { step(results[$0]) }
                    guard Set(ext.map { $0 ?? "" }).count > 1 else { continue }
                    for (k, i) in clash.enumerated() { if let e = ext[k] { lines[i] += " \u{00B7} " + e } }
                }
            }
        }
        return lines
    }
}
