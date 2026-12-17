// Spoken place names to places, with fuzzy matching on top of the search index (trip_plan.md "Resolving names").
//
// The index matches every word (AND, last word as a prefix), so a misheard name ("South Point Mall", "Coca Booth Amphitheater",
// "Few Kway Varina") finds nothing or the wrong thing. The resolver tries the words as spoken first; if that gives no close name it
// searches a fixed list of variants (British/American spellings, adjacent words joined, one word dropped, single words) and
// re-ranks the union by how similar each name is to the spoken words. Deterministic: same index, same words, same focus, same
// answer.
//
// On top of that: an alias table for abbreviations and common names (PlaceAliases), a number check (a spoken "2" does not match "1"),
// and a prior on the kind of place (malls, airports and venues over parking lots, bus stations and neighbourhoods).
import Foundation
import LowbridgeSearch

public struct PlaceCandidate {
    public var result: LowbridgeSearch.SearchResult
    public var similarity: Double
    public var score: Double
    public var exact: Bool
}

public final class PlaceResolver {
    public let index: SearchIndex
    /// A best name similarity at or above this, from the words as spoken, ends the search (no variants).
    public static let strongSimilarity = 0.8
    /// Below this the name is "not found".
    public static let minSimilarity = 0.5
    static let perQueryLimit = 50
    static let maxVariants = 40
    /// Half-size, degrees of latitude, of the box around the focus whose matches are all considered (about 33 km).
    static let nearBoxDeg = 0.3

    public init(index: SearchIndex) { self.index = index }

    // MARK: words

    /// Words that do not identify a place; ignored when comparing names.
    static let stopWords: Set<String> = ["the", "a", "an", "my", "of", "at", "in", "to", "and", "uh", "um"]
    /// Words that describe the kind of place. Dropped in variants; a result whose tags say the same kind gets a small bonus.
    static let typeWords: [String: (key: String, values: Set<String>)] = [
        "mall": ("shop", ["mall"]), "theatre": ("amenity", ["theatre", "cinema"]), "theater": ("amenity", ["theatre", "cinema"]),
        "cinema": ("amenity", ["cinema"]), "hospital": ("amenity", ["hospital"]), "library": ("amenity", ["library"]),
        "hotel": ("tourism", ["hotel", "motel"]), "museum": ("tourism", ["museum"]),
    ]
    /// Words that only narrow the area ("downtown Hillsboro") and may be dropped.
    static let generic: Set<String> = ["downtown", "mall", "center", "centre", "uptown", "midtown"]
    /// Spelling pairs tried both ways in variants (and folded to one form when comparing names).
    static let spellings: [String: String] = ["centre": "center", "theatre": "theater", "amphitheatre": "amphitheater", "harbour": "harbor"]

    static func words(_ s: String) -> [String] {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Letters of the words with a light phonetic folding, for comparing what was heard with what is written.
    static func fold(_ ws: [String]) -> String {
        var s = ws.map { spellings[$0] ?? $0 }.joined()
        for (a, b) in [("ph", "f"), ("qu", "kw"), ("ck", "k"), ("c", "k"), ("q", "k"), ("z", "s"), ("y", "i")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        var out = "", last: Character?
        for ch in s where ch != last { out.append(ch); last = ch }  // doubled letters: "Hillsborough" / "Hilsborough"
        return out
    }

    static func bigrams(_ s: String) -> [String] {
        let a = Array(s)
        return a.count < 2 ? (a.isEmpty ? [] : [s]) : (0..<(a.count - 1)).map { String(a[$0...$0 + 1]) }
    }

    /// Dice coefficient of letter pairs (multiset).
    static func dice(_ a: String, _ b: String) -> Double {
        let x = bigrams(a), y = bigrams(b)
        guard !x.isEmpty, !y.isEmpty else { return a == b ? 1 : 0 }
        var count: [String: Int] = [:]
        for g in y { count[g, default: 0] += 1 }
        var shared = 0
        for g in x where (count[g] ?? 0) > 0 { shared += 1; count[g]! -= 1 }
        return 2 * Double(shared) / Double(x.count + y.count)
    }

    /// Share of the query's letter pairs found in the name.
    static func containment(_ q: String, _ n: String) -> Double {
        let x = bigrams(q), y = bigrams(n)
        guard !x.isEmpty else { return 0 }
        var count: [String: Int] = [:]
        for g in y { count[g, default: 0] += 1 }
        var shared = 0
        for g in x where (count[g] ?? 0) > 0 { shared += 1; count[g]! -= 1 }
        return Double(shared) / Double(x.count)
    }

    /// The part of the spoken words that names the place: "Costco in Durham" -> ["costco"], "the Carolina Theatre" -> ["carolina", "theatre"].
    static func core(_ ws: [String]) -> [String] {
        var w = ws
        if let i = w.firstIndex(of: "in"), i > 0 { w = Array(w[..<i]) }   // "X in <town>": the town narrows, it is not the name
        return w.filter { !stopWords.contains($0) }
    }

    /// Name similarity 0..1 of spoken words and a place name: letter pairs alike overall (Dice), the words without kind and area
    /// words found in the name ("Southpoint" in "The Streets at Southpoint"), and the share of spoken words that are words of the
    /// name (so "terminal 2" prefers "Terminal 2" to "Terminal 1").
    public static func similarity(query: String, name: String) -> Double {
        let q = core(words(query)), n = words(name).filter { !stopWords.contains($0) }
        guard !q.isEmpty, !n.isEmpty else { return 0 }
        let fq = fold(q), fn = fold(n)
        if fq == fn { return 1 }
        let qCore = q.filter { typeWords[$0] == nil && !generic.contains($0) }
        let fc = fold(qCore.isEmpty ? q : qCore)
        let nf = Set(n.map { fold([$0]) })
        let recall = Double(q.filter { w in let f = fold([w]); return nf.contains(f) || nf.contains { $0.hasPrefix(f) && f.count >= 3 } }.count) / Double(q.count)
        var sim = min(0.99, 0.4 * dice(fq, fn) + 0.4 * containment(fc, fn) + 0.2 * recall)
        // a number the driver said ("terminal 2") that the name does not have is another place ("Terminal 1"); not for addresses ("123 Main")
        let numbers = q.dropFirst().filter { $0.allSatisfy(\.isNumber) }
        if !numbers.isEmpty && !numbers.allSatisfy({ n.contains($0) }) { sim *= 0.85 }
        return sim
    }

    // MARK: variants

    /// The queries tried after the words as spoken, in three rounds (a round runs only when the ones before found no close name):
    /// 1. "in" dropped, British/American spelling swapped, two adjacent words joined ("south point" -> "southpoint");
    /// 2. one word dropped from any of those (area and kind words first: "downtown", "mall");
    /// 3. single distinctive words (4+ letters), longest first.
    /// The index treats the last word as a prefix, so "hillsboro" also finds "Hillsborough".
    static func variantRounds(_ query: String) -> [[String]] {
        let ws = words(query).filter { !["the", "a", "an", "my", "uh", "um"].contains($0) }
        guard !ws.isEmpty else { return [] }
        var bases: [[String]] = [ws]
        let spelled = ws.map { w in spellings[w] ?? spellings.first(where: { $0.value == w })?.key ?? w }
        if spelled != ws { bases.append(spelled) }
        var seen: [[String]] = [ws]
        func fresh(_ v: [String]) -> Bool { if v.isEmpty || seen.contains(v) { return false }; seen.append(v); return true }
        var r1: [[String]] = []
        for b in bases {
            for v in [b.filter { $0 != "in" }, b] where fresh(v) { r1.append(v) }
            for i in 0..<max(b.count - 1, 0) {
                let v = Array(b[..<i]) + [b[i] + b[i + 1]] + Array(b[(i + 2)...])
                if fresh(v) { r1.append(v) }
            }
        }
        var r2: [[String]] = []
        func soft(_ w: String) -> Int { generic.contains(w) || typeWords[w] != nil || w == "in" ? 0 : 1 }
        for b in bases + r1 where b.count > 1 {
            for i in b.indices.sorted(by: { (soft(b[$0]), $0) < (soft(b[$1]), $1) }) {
                var v = b; v.remove(at: i); v = v.filter { $0 != "in" }
                if v.contains(where: { soft($0) == 1 }) && fresh(v) { r2.append(v) }   // not "mall" alone
            }
        }
        var r3: [[String]] = []
        for w in Set((bases + r1).flatMap { $0 }).sorted(by: { ($0.count, $1) > ($1.count, $0) })
            where w.count >= 4 && !generic.contains(w) && typeWords[w] == nil && !stopWords.contains(w) && fresh([w]) {
            r3.append([w])
        }
        var budget = maxVariants
        return [r1, r2, r3].map { round in
            let take = Array(round.prefix(max(budget, 0))); budget -= take.count
            return take.map { $0.joined(separator: " ") }
        }
    }

    // MARK: prior

    static let venueAmenities: Set<String> = ["theatre", "arts_centre", "cinema", "hospital", "university", "college", "events_venue", "conference_centre"]
    static let venueTourism: Set<String> = ["museum", "zoo", "theme_park", "gallery", "aquarium"]

    /// How likely a driver means this kind of place by a bare name, -0.1...0.12 (added to the score, scaled by the name similarity, so
    /// it settles near ties and cannot beat a clearly better name): malls, airports, venues and cities up; parking, bus stations and
    /// small neighbourhoods down. Places carry the index's static importance (cities 90+, towns 70, suburbs 50, neighbourhoods and
    /// hamlets 35 and below).
    static func prior(_ r: LowbridgeSearch.SearchResult) -> Double {
        switch r.kind {
        case .place: return r.rank >= 90 ? 0.08 : r.rank >= 70 ? 0.06 : r.rank >= 50 ? 0.02 : r.rank <= 35 ? -0.04 : 0
        case .poi:
            if let p = r.poi {
                if p.shop == "mall" { return 0.12 }
                if let a = p.amenity {
                    if venueAmenities.contains(a) { return 0.06 }
                    if a.hasPrefix("parking") { return -0.1 }
                    if a == "bus_station" { return -0.08 }
                }
                if let t = p.tourism, venueTourism.contains(t) { return 0.06 }
                if p.amenity != nil || p.shop != nil || p.tourism != nil { return 0 }
            }
            return words(r.name).contains("airport") ? 0.08 : 0
        default: return 0
        }
    }

    // MARK: resolve

    func rank(_ results: [LowbridgeSearch.SearchResult], query: String, exactSearch: Bool) -> [PlaceCandidate] {
        let qw = Self.words(query)
        let kind = qw.compactMap { Self.typeWords[$0] }.first
        let addressLike = qw.first.map { $0.allSatisfy { $0.isNumber } } ?? false
        let qFold = Self.fold(Self.core(qw))
        // A name that is a town as well as a shop ("Burlington": a store in Durham, and the city 75 km away): the town wins, unless the
        // words name a kind of place or the town is over 150 km away (a hamlet "Crabtree" in the mountains is not "Crabtree" in Raleigh).
        func settlement(_ c: PlaceCandidate) -> Int {
            kind == nil && c.result.kind == .place && c.similarity >= 0.95 && (c.result.distanceM ?? 0) <= 150_000 ? 1 : 0
        }
        return results.map { r in
            let sim = Self.similarity(query: query, name: r.name)
            let near = r.distanceM.map { 1 / (1 + $0 / 1000 / 20) } ?? 0.5
            // a trip is rarely meant to go across the state: past 50 km, the farther the weaker (300 km: half)
            let far = r.distanceM.map { 1 / (1 + max(0, $0 / 1000 - 50) / 250) } ?? 1
            var typeBonus = 0.0
            if let k = kind, let poi = r.poi {
                let v: String? = k.key == "shop" ? poi.shop : k.key == "amenity" ? poi.amenity : poi.tourism
                if let v, k.values.contains(v) { typeBonus = 1 }
            }
            let kindW: Double = addressLike ? 1 : { switch r.kind { case .poi, .place: return 1; case .street: return 0.6; case .address: return 0.5 } }()
            let score = kindW * far * (0.6 * sim + 0.15 * near + 0.05 * r.score + 0.2 * typeBonus + Self.prior(r) * sim)
            let exact = exactSearch && qFold == Self.fold(Self.words(r.name).filter { !Self.stopWords.contains($0) })
            return PlaceCandidate(result: r, similarity: sim, score: score, exact: exact)
        }.sorted { (settlement($0), $0.score, -$0.result.id) > (settlement($1), $1.score, -$1.result.id) }
    }

    /// Best places for spoken words near `focus`, best first; empty when nothing is similar enough. `fuzzy` is true when the best
    /// one did not come from the words as spoken.
    public func candidates(_ query: String, focus: LowbridgeSearch.Coordinate?) throws -> (best: [PlaceCandidate], fuzzy: Bool) {
        // an abbreviation or common name: the first of its names the index has, compared with that name (so the result is a fuzzy match)
        for target in PlaceAliases.targets(for: query) ?? [] {
            let (c, _) = try search(target, focus: focus, variants: false)
            if let b = c.first, b.similarity >= Self.strongSimilarity { return (c, true) }
        }
        return try search(query, focus: focus)
    }

    /// `candidates` without aliases.
    func search(_ query: String, focus: LowbridgeSearch.Coordinate?, variants: Bool = true) throws -> (best: [PlaceCandidate], fuzzy: Bool) {
        func run(_ text: String) throws -> [LowbridgeSearch.SearchResult] {
            var first = SearchQuery(text: text, focus: focus, limit: Self.perQueryLimit)
            first.readings = false  // "Costco in Durham" stays a fuzzy match: the planner does its own readings
            var r = try index.search(first).results
            if let f = focus {
                // Every named place near the focus too: a common word ("southpoint", 500 matches, mostly addresses) can push the one meant out of the top 50.
                let d = Self.nearBoxDeg, cosLat = max(cos(f.lat * .pi / 180), 0.2)
                var q = SearchQuery(text: text, focus: f, kinds: [.poi, .place], limit: 300)
                q.bbox = [f.lon - d / cosLat, f.lat - d, f.lon + d / cosLat, f.lat + d]
                q.readings = false
                let have = Set(r.map(\.id))
                r += try index.places(matching: q).results.filter { !have.contains($0.id) }
            }
            return r
        }
        let firstResults = try run(query)
        let first = rank(firstResults, query: query, exactSearch: true).filter { $0.similarity >= Self.minSimilarity }
        if let b = first.first, b.similarity >= Self.strongSimilarity || !variants { return (first, false) }
        var seen = Set(firstResults.map(\.id)), all = firstResults
        var ranked = first
        for (i, round) in Self.variantRounds(query).enumerated() {
            // single words (round 3) only when nothing similar was found: they are slow for common words ("south": 0.4 s)
            if i == 2 && !ranked.isEmpty { break }
            for v in round { for r in try run(v) where !seen.contains(r.id) { seen.insert(r.id); all.append(r) } }
            ranked = rank(all, query: query, exactSearch: false).filter { $0.similarity >= Self.minSimilarity }
            if let b = ranked.first, b.similarity >= Self.strongSimilarity { break }
        }
        let firstIds = Set(first.map(\.result.id))
        return (ranked, !(ranked.first.map { firstIds.contains($0.result.id) } ?? false))
    }

    /// The best place for spoken words, or nil.
    public func resolve(_ query: String, kind: PlaceKind = .place, focus: LowbridgeSearch.Coordinate?) throws -> ResolvedPlace? {
        let (c, fuzzy) = try candidates(query, focus: focus)
        guard let b = c.first else { return nil }
        let r = b.result
        return ResolvedPlace(query: query, kind: kind, match: (b.exact && !fuzzy) ? .exact : .fuzzy, name: r.name, context: r.context,
                             lat: r.location.lat, lon: r.location.lon, osm: r.osm, similarity: (b.similarity * 100).rounded() / 100, category: nil)
    }
}
