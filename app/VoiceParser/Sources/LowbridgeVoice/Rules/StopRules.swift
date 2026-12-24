import Foundation

// LB-080: deterministic clean-up of the model's destination and stops, mapped to trip_request.md JSON.
// The model proposes; these rules only remove or retype, they never add a place:
//   - category words: a stop or destination whose words are a spoken category word of trip_request.md
//     ("gas station", "a donut place", "the nearest hospital") becomes that category id; a name that appears
//     capitalized in the sentence is never a category (so "Starbucks" is not `coffee`)
//   - grounding: a place or brand stop whose words are not in the sentence is dropped (invented stops), and so
//     is a category stop whose category words are not in the sentence outside the destination
//   - a stop that repeats the destination, or a duplicate, is dropped
//   - optional (strategy "narrowlex"): a category word said outside the destination that no kept stop covers is
//     added as a category stop (dev run 2: the model left out 4 of 12 dev category stops); ambiguous words
//     (food, lunch, dinner, breakfast, snacks, er) and capitalized words (part of a name) are not used for this
//   - where: near_destination only for the stop named closest before a "near the destination" phrase ("near there",
//     "near the <place>", "close to there", "around there", "of where we're going", "at the destination");
//     every other stop is on_the_way (dev run 1: the model's own choice put 6 of 12 dev stops near the destination)

public enum PlaceKind: String, Sendable { case place, brand, category }
public enum StopWhere: String, Sendable { case onTheWay = "on_the_way", nearDestination = "near_destination" }

public struct ModelPlace: Sendable {
    public var words: String, kind: PlaceKind, category: String
    public init(words: String, kind: PlaceKind, category: String) { self.words = words; self.kind = kind; self.category = category }
}

public struct ModelStop: Sendable {
    public var place: ModelPlace, where_: StopWhere
    public init(_ place: ModelPlace, where_: StopWhere) { self.place = place; self.where_ = where_ }
}

public enum StopRules {
    /// Spoken words per category id (trip_request.md "Stop categories", the ids of StopCategories.all).
    public static let lexicon: [(String, [String])] = [
        ("fuel", ["gas", "gas station", "fuel", "fill up", "petrol", "petrol station", "filling station", "service station"]),
        ("ev_charging", ["charger", "charging station", "ev charger", "ev charging", "ev charging station", "supercharger",
                         "chargers", "superchargers", "fast charger", "charge", "charging", "recharge", "recharging", "charging stop", "charging spot"]),
        ("coffee", ["coffee", "coffee shop", "cafe", "coffee place"]),
        ("pharmacy", ["pharmacy", "drugstore", "drug store"]),
        ("restaurant", ["restaurant", "somewhere to eat", "something to eat", "place to eat", "lunch", "dinner", "breakfast", "food",
                        "eat", "eat somewhere", "a bite", "bite to eat", "grab a bite", "get a bite", "grab a bite to eat", "something to grab"]),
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
    static let leading: Set<String> = ["like", "um", "uh", "a", "an", "the", "my", "some", "nearest", "closest", "nearby", "any", "another", "one"]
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
        while let f = parts.first, parts.count > 1 {
            // "the" goes only before "nearest" or "closest": it starts real names too ("The Streets at Southpoint")
            let theNearest = f.lowercased() == "the" && ["nearest", "closest"].contains(parts[1].lowercased())
            guard theNearest || ["like", "um", "uh", "a", "an", "my", "nearest", "closest", "some"].contains(f.lowercased()) else { break }
            parts.removeFirst()
        }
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
        case .place: return ["query": q, "kind": KnownBrands.isBrand(q) ? "brand" : "place"]   // LB-088: a known chain is a brand
        }
    }

    /// The model's answer mapped without any rule (the "raw" ablation): category ids from the enum.
    public static func rawPlace(_ p: ModelPlace) -> [String: Any] {
        p.kind == .category ? ["query": p.category, "kind": "category"] : ["query": p.words, "kind": p.kind.rawValue]
    }

    /// Stops after the rules: retyped, grounded in the sentence, no repeat of the destination, no duplicates, at most 4.
    public static func stops(_ stops: [ModelStop], destination: [String: Any], destinationWords: String, utterance: String,
                             whereByRule: Bool = false, recover: Bool = false) -> [[String: Any]] {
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
        var words: [String] = []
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
            words.append(s.place.words)
            if out.count == 4 { break }
        }
        if recover {
            for (d, w) in recoverCategories(out, destinationWords: destinationWords, utterance: utterance) where out.count < 4 {
                var d = d; d["where"] = StopWhere.onTheWay.rawValue
                out.append(d); words.append(w)
            }
        }
        return whereByRule ? assignWhere(out, spokenWords: words, utterance: utterance) : out
    }

    static let nearPhrases = [
        "near there", "near the", "near where", "near it", "nearby there", "close to there", "close to the", "close to where",
        "around there", "of where we re going", "of where were going", "of where i m going", "of where im going", "of the destination",
        "at the destination", "near my destination", "by the destination", "next to the",
    ]

    /// Word offset of the first "near the destination" phrase in `utterance`, if any.
    public static func nearCue(_ utterance: String) -> Int? {
        let w = norm(utterance.replacingOccurrences(of: "'", with: " ").replacingOccurrences(of: "’", with: " "))
        var best: Int?
        for p in nearPhrases {
            let n = p.split(separator: " ").map(String.init)
            guard n.count <= w.count else { continue }
            for i in 0...(w.count - n.count) where Array(w[i..<(i + n.count)]) == n { best = min(best ?? i, i); break }
        }
        return best
    }

    /// Sets `where` on stops (trip_request.md keys): near_destination for the stop named closest before the
    /// near phrase (or, if none is before it, the first one after it); on_the_way for the rest.
    public static func assignWhere(_ stops: [[String: Any]], spokenWords: [String], utterance: String) -> [[String: Any]] {
        var out = stops.map { s -> [String: Any] in var d = s; d["where"] = StopWhere.onTheWay.rawValue; return d }
        guard let cue = nearCue(utterance), !out.isEmpty else { return out }
        let said = norm(utterance.replacingOccurrences(of: "'", with: " ").replacingOccurrences(of: "’", with: " "))
        func position(_ words: String) -> Int? {
            let n = norm(words.replacingOccurrences(of: "'", with: " ").replacingOccurrences(of: "’", with: " ")).filter { !leading.contains($0) }
            guard let first = n.first else { return nil }
            return said.indices.filter { said[$0] == first }.min(by: { abs($0 - cue) < abs($1 - cue) })
        }
        let pos = spokenWords.map(position)
        let before = pos.enumerated().compactMap { i, p in p.flatMap { $0 <= cue ? (i, $0) : nil } }.max(by: { $0.1 < $1.1 })
        let after = pos.enumerated().compactMap { i, p in p.flatMap { $0 > cue ? (i, $0) : nil } }.min(by: { $0.1 < $1.1 })
        if let k = (before ?? after)?.0 { out[k]["where"] = StopWhere.nearDestination.rawValue }
        return out
    }

    static let notRecovered: Set<String> = ["food", "lunch", "dinner", "breakfast", "snacks", "er", "convenience"]

    /// Category stops for category words said outside the destination that `stops` does not already cover,
    /// as (stop, spoken words), in spoken order.
    public static func recoverCategories(_ stops: [[String: Any]], destinationWords: String, utterance: String) -> [([String: Any], String)] {
        let said = norm(utterance)
        let destNorm = norm(destinationWords)
        // words written capitalized (part of a name: "Duke University Hospital"), unless all capitals ("ATM", "ER")
        let cased = utterance.folding(options: .diacriticInsensitive, locale: nil).replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "").components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        var blocked = Set<Int>()
        if cased.count == said.count {
            for (i, w) in cased.enumerated() where w.first!.isUppercase && !(w.count > 1 && w == w.uppercased()) && i > 0 { blocked.insert(i) }
        }
        if !destNorm.isEmpty && destNorm.count <= said.count {
            for i in 0...(said.count - destNorm.count) where Array(said[i..<(i + destNorm.count)]) == destNorm { blocked.formUnion(i..<(i + destNorm.count)) }
        }
        let have = Set(stops.compactMap { $0["kind"] as? String == "category" ? $0["query"] as? String : nil })
        var found: [(Int, String, String)] = []
        for (id, phrases) in lexicon where !have.contains(id) {
            var best: (Int, String)?
            for p in phrases where !notRecovered.contains(p) {
                let n = norm(p)
                guard n.count <= said.count else { continue }
                for i in 0...(said.count - n.count) where Array(said[i..<(i + n.count)]) == n && blocked.isDisjoint(with: i..<(i + n.count)) {
                    if best == nil || i < best!.0 || (i == best!.0 && p.count > best!.1.count) { best = (i, p) }
                    break
                }
            }
            if let b = best { found.append((b.0, id, b.1)) }
        }
        return found.sorted { $0.0 < $1.0 }.map { (["query": $0.1, "kind": "category"], $0.2) }
    }

    /// True when the sentence, outside the destination's name, asks to stop somewhere. Used to say so when no stop was kept.
    public static func asksForStop(destinationWords: String, utterance: String) -> Bool {
        var said = norm(utterance)
        let destNorm = norm(destinationWords)
        if !destNorm.isEmpty && destNorm.count <= said.count {
            for i in 0...(said.count - destNorm.count) where Array(said[i..<(i + destNorm.count)]) == destNorm {
                said.replaceSubrange(i..<(i + destNorm.count), with: ["|"]); break
            }
        }
        let negations: Set<String> = ["no", "not", "non", "without", "never", "dont", "bus"]
        for (i, w) in said.enumerated() {
            let swingBy = w == "swing" && i + 1 < said.count && said[i + 1] == "by"
            guard w == "stop" || w == "stops" || w == "stopping" || swingBy else { continue }
            if i + 1 < said.count && said[i + 1] == "sign" { continue }
            if i > 0 && negations.contains(said[i - 1]) { continue }
            // "no need to stop", "don't want to stop"
            if i > 2 && said[i - 1] == "to" && ["need", "want"].contains(said[i - 2]) && negations.contains(said[i - 3]) { continue }
            return true
        }
        return false
    }

    public static func rawStops(_ stops: [ModelStop]) -> [[String: Any]] {
        stops.prefix(4).map { s in var d = rawPlace(s.place); d["where"] = s.where_.rawValue; return d }
    }
}
