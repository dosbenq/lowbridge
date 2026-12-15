import Foundation

// LB-080: deterministic clean-up of the model's destination and stops, mapped to trip_request.md JSON.
// The model proposes; these rules only remove or retype, they never add a place:
//   - category words: a stop or destination whose words are a spoken category word of trip_request.md
//     ("gas station", "a donut place", "the nearest hospital") becomes that category id; a name that appears
//     capitalized in the sentence is never a category (so "Starbucks" is not `coffee`)
//   - grounding: a place or brand stop whose words are not in the sentence is dropped (invented stops), and so
//     is a category stop whose category words are not in the sentence outside the destination
//   - a stop that repeats the destination, or a duplicate, is dropped

public enum PlaceKind: String { case place, brand, category }
public enum StopWhere: String { case onTheWay = "on_the_way", nearDestination = "near_destination" }

public struct ModelPlace {
    public var words: String, kind: PlaceKind, category: String
    public init(words: String, kind: PlaceKind, category: String) { self.words = words; self.kind = kind; self.category = category }
}

public struct ModelStop {
    public var place: ModelPlace, where_: StopWhere
    public init(_ place: ModelPlace, where_: StopWhere) { self.place = place; self.where_ = where_ }
}

public enum StopRules {
    /// Spoken words per category id (trip_request.md "Stop categories", the ids of StopCategories.all).
    public static let lexicon: [(String, [String])] = [
        ("fuel", ["gas", "gas station", "fuel", "fill up", "petrol", "petrol station", "filling station", "service station"]),
        ("ev_charging", ["charger", "charging station", "ev charger", "ev charging", "ev charging station", "supercharger"]),
        ("coffee", ["coffee", "coffee shop", "cafe", "coffee place"]),
        ("pharmacy", ["pharmacy", "drugstore", "drug store"]),
        ("restaurant", ["restaurant", "somewhere to eat", "something to eat", "place to eat", "lunch", "dinner", "breakfast", "food"]),
        ("fast_food", ["fast food", "drive through", "drive thru", "burger", "burgers", "fast food place"]),
        ("pizza", ["pizza", "pizza place", "pizzeria"]),
        ("bakery", ["bakery", "donut", "donuts", "doughnut", "doughnuts", "donut shop", "donut place"]),
        ("ice_cream", ["ice cream", "ice cream place", "ice cream shop"]),
        ("grocery", ["grocery", "groceries", "grocery store", "supermarket"]),
        ("convenience", ["convenience store", "convenience", "snacks"]),
        ("restroom", ["restroom", "bathroom", "toilet", "restrooms", "bathrooms"]),
        ("bank", ["bank"]),
        ("hospital", ["hospital", "er", "emergency room"]),
        ("car_wash", ["car wash"]),
        ("atm", ["atm", "cash machine"]),
        ("parking", ["parking", "place to park", "somewhere to park", "parking lot", "parking garage", "parking spot"]),
        ("hotel", ["hotel", "motel", "place to stay", "somewhere to stay"]),
    ]
    static let leading: Set<String> = ["a", "an", "the", "my", "some", "nearest", "closest", "nearby", "any", "another", "one"]
    static let trailing: Set<String> = ["place", "shop", "store", "spot", "stop", "somewhere", "nearby", "please"]

    /// Lowercased words without punctuation (apostrophes dropped), for comparisons.
    public static func norm(_ s: String) -> [String] {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
        return folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// The category id spoken by `words`, if the words are (only) a category word.
    public static func category(for words: String) -> String? {
        var w = norm(words)
        while let f = w.first, leading.contains(f) { w.removeFirst() }
        for attempt in 0..<2 {
            let phrase = w.joined(separator: " ")
            for (id, phrases) in lexicon where phrases.contains(phrase) { return id }
            if attempt == 0, let l = w.last, trailing.contains(l), w.count > 1 { w.removeLast() } else { break }
        }
        return nil
    }

    /// The spoken words without a leading article, "my", "nearest" or "closest", and without edge punctuation.
    public static func cleanQuery(_ words: String) -> String {
        var parts = words.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters.subtracting(CharacterSet(charactersIn: "'"))))
            .split(separator: " ").map(String.init)
        while let f = parts.first, parts.count > 1, ["a", "an", "my", "nearest", "closest", "some"].contains(f.lowercased()) { parts.removeFirst() }
        return String(parts.joined(separator: " ").prefix(80))
    }

    static func contains(_ hay: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= hay.count else { return false }
        for i in 0...(hay.count - needle.count) where Array(hay[i..<(i + needle.count)]) == needle { return true }
        return false
    }

    /// True if some word of `words` is written with a capital letter where it appears in `utterance`.
    static func capitalized(_ words: String, in utterance: String) -> Bool {
        let wanted = Set(norm(words))
        for tok in utterance.split(whereSeparator: { $0 == " " || $0 == "," }) {
            let t = String(tok)
            if let f = t.first(where: { $0.isLetter }), f.isUppercase, !norm(t).isEmpty, wanted.contains(norm(t)[0]) { return true }
        }
        return false
    }

    /// A place mapped to trip_request.md: {query, kind}.
    public static func place(_ p: ModelPlace, utterance: String) -> [String: Any] {
        if let id = category(for: p.words) { return ["query": id, "kind": "category"] }
        let q = cleanQuery(p.words)
        switch p.kind {
        case .category:
            if capitalized(p.words, in: utterance) || q.isEmpty { return ["query": q.isEmpty ? p.words : q, "kind": "brand"] }
            return ["query": p.category, "kind": "category"]
        case .brand: return ["query": q, "kind": "brand"]
        case .place: return ["query": q, "kind": "place"]
        }
    }

    /// The model's answer mapped without any rule (the "raw" ablation): category ids from the enum.
    public static func rawPlace(_ p: ModelPlace) -> [String: Any] {
        p.kind == .category ? ["query": p.category, "kind": "category"] : ["query": p.words, "kind": p.kind.rawValue]
    }

    /// Stops after the rules: retyped, grounded in the sentence, no repeat of the destination, no duplicates, at most 4.
    public static func stops(_ stops: [ModelStop], destination: [String: Any], destinationWords: String, utterance: String) -> [[String: Any]] {
        let said = norm(utterance)
        let destNorm = norm(destinationWords)
        // the sentence without the destination's words, to ground category words
        var outside = said
        if contains(said, destNorm), !destNorm.isEmpty {
            for i in 0...(said.count - destNorm.count) where Array(said[i..<(i + destNorm.count)]) == destNorm {
                outside = Array(said[..<i]) + ["|"] + Array(said[(i + destNorm.count)...]); break
            }
        }
        var out: [[String: Any]] = []
        var seen = Set<String>()
        for s in stops {
            var d = place(s.place, utterance: utterance)
            let kind = d["kind"] as! String, query = d["query"] as! String
            if kind == "category" {
                let phrases = lexicon.first(where: { $0.0 == query })?.1 ?? []
                guard phrases.contains(where: { contains(outside, norm($0)) }) else { continue }
            } else {
                let w = norm(query)
                guard !w.isEmpty, w.allSatisfy({ said.contains($0) }) else { continue }
                if !destNorm.isEmpty && (w == destNorm || contains(destNorm, w)) { continue }
            }
            if kind == (destination["kind"] as? String) && norm(query) == norm(destination["query"] as? String ?? "") { continue }
            let key = kind + "|" + norm(query).joined(separator: " ")
            guard seen.insert(key).inserted else { continue }
            d["where"] = s.where_.rawValue
            out.append(d)
            if out.count == 4 { break }
        }
        return out
    }

    public static func rawStops(_ stops: [ModelStop]) -> [[String: Any]] {
        stops.prefix(4).map { s in var d = rawPlace(s.place); d["where"] = s.where_.rawValue; return d }
    }
}
