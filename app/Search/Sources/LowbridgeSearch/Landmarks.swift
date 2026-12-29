import Foundation

/// Well-known places that are on the phone: `landmarks.tsv`, made by scripts/landmarks/build_landmarks.py from OpenStreetMap
/// (search.md, "Well-known places"). The published search data lacks most places mapped as relations (the Art Institute of
/// Chicago, the Met) and every airport, and ranks a museum no higher than the parking lot named after it.
public final class Landmarks: @unchecked Sendable {
    struct Place {
        let osm: String, location: Coordinate, kind: String, fame: Int, town: String, name: String
        /// The name and the other names, each as folded words.
        let names: [[String]]
    }

    /// A place that matches, and how well. `strong`: what was typed is its name, or plainly means it ("Logan Airport").
    /// `named`: the whole of a name of two or more words, so it is meant wherever the user is.
    struct Match { let result: SearchResult, names: [[String]], strong: Bool, named: Bool }

    /// Ids of these results, apart from every index row and gazetteer place.
    static let idBit = 1 << 59
    static let limit = 5
    private static let namedBonus = 0.1
    private static let sharedNames: Set<String> = ["amenity=place_of_worship", "amenity=library", "amenity=townhall"]
    private static let farM = 100_000.0
    /// The `rank` of a place with fame 5: named in several languages, known well beyond its town.
    private static let knownRank = 80

    let places: [Place]
    private let gates: [String: Int]
    private let byWord: [String: [Int32]]
    private let vocabulary: [String]

    /// Read when first asked for, which takes over 100 ms: ask off the main thread (`PlaceFinder` does).
    public static let bundled: Landmarks? = text("landmarks").map { Landmarks(tsv: $0, gates: text("airport-gates") ?? "") }

    private static func text(_ name: String) -> String? {
        Bundle.module.url(forResource: name, withExtension: "tsv").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// `gates`: how many boarding gates each airport has (airport-gates.tsv: OSM id, tab, count).
    init(tsv: String, gates: String = "") {
        self.gates = Dictionary(gates.split(separator: "\n").compactMap { line -> (String, Int)? in
            let f = line.split(separator: "\t")
            guard f.count == 2, let n = Int(f[1]) else { return nil }
            return (String(f[0]), n)
        }, uniquingKeysWith: { a, _ in a })
        var places: [Place] = [], byWord: [String: [Int32]] = [:]
        places.reserveCapacity(24_000); byWord.reserveCapacity(32_000)
        // Split as bytes: splitting a String looks for grapheme boundaries and takes several times longer.
        func text(_ s: Substring.UTF8View) -> String { String(Substring(s)) }
        for line in tsv.utf8.split(separator: UInt8(ascii: "\n")) {
            let f = line.split(separator: UInt8(ascii: "\t"), omittingEmptySubsequences: false).map(text)
            guard f.count == 8, let lat = Double(f[1]), let lon = Double(f[2]), let fame = Int(f[4]) else { continue }
            var names = [Self.fold(SearchIndex.tokens(f[6]))]
            if !f[7].isEmpty { names += f[7].utf8.split(separator: UInt8(ascii: "|")).map { Self.fold(SearchIndex.tokens(text($0))) } }
            names.removeAll(where: \.isEmpty)
            guard !names.isEmpty else { continue }
            let i = Int32(places.count)
            for n in names { for w in n where byWord[w]?.last != i { byWord[w, default: []].append(i) } }
            places.append(Place(osm: f[0], location: Coordinate(lat: lat, lon: lon), kind: f[3], fame: fame, town: f[5], name: f[6], names: names))
        }
        self.places = places; self.byWord = byWord
        vocabulary = byWord.keys.sorted()
    }

    /// Words as they are compared: no "the" or "and", and saint, mount and fort in their short forms.
    static func fold(_ words: [String]) -> [String] {
        let short = ["saint": "st", "mount": "mt", "fort": "ft"]
        let out = words.filter { $0 != "the" && $0 != "and" }.map { short[$0] ?? $0 }
        // "AND Airport" (the code of Anderson, Indiana) is not every airport
        return out.isEmpty || (out.count == 1 && out.count < words.count && kindWords.contains(out[0])) ? words : out
    }

    /// Words that say what kind of place is meant: with one of them, part of a long name is enough ("Hobby Airport").
    private static let kindWords: Set<String> = ["airport", "stadium", "museum", "park", "zoo", "aquarium", "university", "college",
                                                 "bridge", "center", "centre", "field", "arena", "memorial", "monument", "planetarium",
                                                 "observatory", "hall", "theater", "theatre", "institute", "gallery", "market", "mall",
                                                 "library", "tower", "pier", "garden", "gardens", "amphitheatre", "amphitheater"]
    /// Words too common to tell one place from another: "market street" and "city hall" do not mean a longer name that has them.
    private static let commonWords: Set<String> = ["of", "street", "avenue", "road", "city", "county", "state", "national", "north",
                                                   "south", "east", "west", "central", "new", "old", "first", "high"]

    private enum Grade: Int { case weak, strong, exact }

    /// How the typed words match one name. `prefix`: the last word may still be being typed.
    private static func grade(_ q: [String], _ n: [String], prefix: Bool) -> (Grade, Double)? {
        func same(_ typed: String, _ word: String, last: Bool) -> Bool { typed == word || (last && prefix && word.hasPrefix(typed)) }
        let leading = q.count <= n.count && q.indices.allSatisfy { same(q[$0], n[$0], last: $0 == q.count - 1) }
        if leading {
            if q.count == n.count {
                if q.last == n.last { return (.exact, 1) }
                // still being typed: "art institute of chica" is meant; "alamo" for the Alamodome is only a start
                return q.count > 1 ? (.strong, 0.97) : q[0].count >= 4 ? (.weak, 0.7) : nil
            }
            // "Art Institute" of Chicago, the "Field Museum" of Natural History
            if q.count > 1, ["of", "at"].contains(n[q.count]) { return (.strong, 0.95) }
            if q.count > 1 || q[0].count >= 4 { return (.weak, 0.6 + 0.3 * Double(q.count) / Double(n.count)) }
            return nil
        }
        // another name for short, with what it is: "NC State" University
        if q.count > n.count, n.joined().count >= 4, Array(q.prefix(n.count)) == n, q.dropFirst(n.count).allSatisfy(kindWords.contains) { return (.strong, 0.95) }
        guard q.count > 1, q.indices.allSatisfy({ i in n.contains { same(q[i], $0, last: i == q.count - 1) } }) else { return nil }
        let telling = q.contains { !kindWords.contains($0) && !commonWords.contains($0) }
        // words out of the name's order, none of them telling: "market street" is not the Maxwell Street Market
        var rest = n[...]
        let inOrder = q.allSatisfy { w in rest.firstIndex { same(w, $0, last: true) }.map { rest = rest[($0 + 1)...]; return true } ?? false }
        guard telling || inOrder else { return nil }
        let meant = telling && q.contains(where: kindWords.contains)
        return meant ? (.strong, 0.9) : (.weak, 0.5 + 0.3 * Double(q.count) / Double(n.count))
    }

    /// The places the words name, best first, at most `limit`.
    func matches(_ words: SearchIndex.QueryWords, focus: Coordinate?, bbox: [Double]? = nil) -> [Match] {
        let q = Self.fold(words.words.map(SearchIndex.strip))
        guard !q.isEmpty, q.joined().count >= 3, SearchIndex.houseNumber(q[0]) == nil || q.count == 1 else { return [] }
        var found: [(Match, Double)] = []
        for i in candidates(q, prefix: words.prefixLast) {
            let p = places[Int(i)]
            if let b = bbox, !(b[0]...b[2] ~= p.location.lon && b[1]...b[3] ~= p.location.lat) { continue }
            // "field museum chicago": the town at the end says which one
            var typed = q, inTown = false
            let town = Self.fold(SearchIndex.tokens(p.town))
            if !town.isEmpty, q.count > town.count, Array(q.suffix(town.count)) == town, !p.names.contains(where: { Self.grade(q, $0, prefix: words.prefixLast) != nil }) {
                typed = Array(q.dropLast(town.count))
                if ["in", "of"].contains(typed.last ?? "") { typed.removeLast() }
                inTown = true
            }
            var best: (Grade, Double)?
            for n in p.names {
                if let g = Self.grade(typed, n, prefix: words.prefixLast && !inTown), g.0.rawValue > (best?.0.rawValue ?? -1) || (g.0 == best?.0 && g.1 > best!.1) { best = g }
            }
            guard let (grade, text) = best else { continue }
            let distance = focus.map { SearchIndex.haversine($0, p.location) }
            if grade == .weak, (distance ?? .infinity) > 100_000, p.fame < 6 { continue }
            let rank = 60 + 4 * p.fame
            // churches, libraries and town halls share their names, so they are ordered like everything else
            let shared = p.fame < 5 && Self.sharedNames.contains(p.kind)
            let strong = grade != .weak && !shared
            let named = strong && ((grade == .exact && typed.count > 1) || inTown)
            // the place with exactly this name before a nearer one that only has the words: "University of Chicago" is not "... of Illinois Chicago"
            var r = SearchResult(id: Self.idBit | Int(i), kind: .poi, name: p.name, context: p.town, location: p.location, distanceM: distance,
                                 score: SearchIndex.score(text: text, near: distance, rank: rank) + (named ? Self.namedBonus : 0), osm: p.osm)
            r.rank = rank
            let tag = p.kind.split(separator: "=").map(String.init)
            if tag.count == 2, ["amenity", "shop", "tourism"].contains(tag[0]) {
                r.poi = PoiTags(amenity: tag[0] == "amenity" ? tag[1] : nil, shop: tag[0] == "shop" ? tag[1] : nil, cuisine: nil,
                                brand: nil, brandWikidata: nil, tourism: tag[0] == "tourism" ? tag[1] : nil)
            }
            found.append((Match(result: r, names: p.names, strong: strong, named: named), r.score))
        }
        return found.sorted { ($1.1, $0.0.result.name, $0.0.result.id) < ($0.1, $1.0.result.name, $1.0.result.id) }.prefix(Self.limit).map(\.0)
    }

    /// Places that have the rarest of the typed words; the rest is checked name by name.
    private func candidates(_ q: [String], prefix: Bool) -> [Int32] {
        func starting(_ w: String) -> [Int32] {
            var lo = 0, hi = vocabulary.count
            while lo < hi { let m = (lo + hi) / 2; if vocabulary[m] < w { lo = m + 1 } else { hi = m } }
            var out = Set<Int32>()
            while lo < vocabulary.count, vocabulary[lo].hasPrefix(w) { out.formUnion(byWord[vocabulary[lo]]!); lo += 1 }
            return Array(out)
        }
        let whole = prefix ? Array(q.dropLast()) : q
        // every typed word must be in a name, except a town or a word added to a short name, so the two rarest words are enough
        let lists = whole.compactMap { byWord[$0] }.sorted { $0.count < $1.count }
        guard !lists.isEmpty else { return starting(q.last!) }
        return Array(Set(lists.prefix(2).joined()))
    }

    // MARK: "airport" and "mall"

    /// The airports a driver asking for "airport" means, within 250 km, best first. One with flights counts at its true distance:
    /// that is one with boarding gates mapped, not one with a grand name. The others count as farther than they are, so a small
    /// field has to be much nearer to come first. Past 80 km (50 miles) each further km counts three times, so that
    /// a list does not fill with airports nobody there would drive to. Military fields and seaplane bases are left to a search by
    /// name.
    func airports(near focus: Coordinate, limit: Int = 6) -> [SearchResult] {
        func has(_ p: Place, _ words: [String]) -> Bool { words.contains { p.name.contains($0) } }
        /// How many times its distance an airport counts as.
        func weight(_ p: Place) -> Double {
            let n = gates[p.osm] ?? 0
            if n >= 3 { return 1 }
            if n > 0 || has(p, ["International"]) { return 2 }   // not every airport has its gates mapped
            if has(p, ["Regional"]) { return 2.5 }
            return p.fame < 2 || has(p, ["Municipal", "Executive", "County", "Airpark", "Air Park", "Airfield", "Memorial"]) ? 4 : 3
        }
        var found: [(cost: Double, distance: Double, index: Int)] = []
        for (i, p) in places.enumerated() where p.kind == "aeroway=aerodrome" {
            if has(p, ["Air Force", "Army", "Naval", "Marine Corp", "Joint Base", "Space Force", "Reserve Base", "Air Base", "Seaplane"]) { continue }
            let d = SearchIndex.haversine(focus, p.location)
            if d <= 250_000 { found.append((d * weight(p) + 2 * max(d - 80_000, 0), d, i)) }
        }
        var names = Set<String>()   // one field mapped twice
        return found.sorted { ($0.cost, $0.index) < ($1.cost, $1.index) }.filter { names.insert(places[$0.index].name).inserted }
            .prefix(limit).map { result($0.index, distance: $0.distance) }
    }

    /// The malls widely enough known to be in this table within 40 km, nearest first: the search data has no sign that tells the
    /// big mall of a town from a row of shops that OpenStreetMap also calls a mall.
    func malls(near focus: Coordinate, limit: Int = 4) -> [SearchResult] {
        let found = places.enumerated().filter { $0.element.kind == "shop=mall" }
            .map { (distance: SearchIndex.haversine(focus, $0.element.location), index: $0.offset) }.filter { $0.distance <= 40_000 }
        return found.sorted { ($0.distance, $0.index) < ($1.distance, $1.index) }.prefix(limit).map {
            var r = result($0.index, distance: $0.distance)
            r.category = "mall"
            r.poi = PoiTags(amenity: nil, shop: "mall", cuisine: nil, brand: nil, brandWikidata: nil, tourism: nil)
            return r
        }
    }

    private func result(_ index: Int, distance: Double) -> SearchResult {
        let p = places[index], rank = 60 + 4 * p.fame
        var r = SearchResult(id: Self.idBit | index, kind: .poi, name: p.name, context: p.town, location: p.location, distanceM: distance,
                             score: SearchIndex.score(text: 1, near: distance, rank: rank), osm: p.osm)
        r.rank = rank
        return r
    }

    /// `known` first, then what was found: not the same place again, not the gates, lounges and airline desks that Overture files
    /// at an airport, and not a second mapping of a place of one name. The search data's own copy of a place replaces the one here,
    /// as it has the town and the tags.
    static func lead(_ known: [SearchResult], into results: [SearchResult], filedWithin metres: Double = 0) -> [SearchResult] {
        func twice(_ a: SearchResult, _ b: SearchResult, within: Double) -> Bool {
            SearchIndex.haversine(a.location, b.location) < within && SearchIndex.tokens(a.name) == SearchIndex.tokens(b.name)
        }
        var out = known.map { k in results.first { $0.osm == k.osm && $0.kind == .poi && $0.id & idBit == 0 } ?? k }
        for r in results {
            guard r.kind == .poi, r.id & idBit == 0 else {
                if !out.contains(where: { $0.id == r.id }) { out.append(r) }
                continue
            }
            let filed = r.source == "overture" && known.contains { SearchIndex.haversine(r.location, $0.location) < metres }
            if !filed, !out.contains(where: { $0.osm == r.osm || twice($0, r, within: 1000) }) { out.append(r) }
        }
        return out
    }

    // MARK: with what the search data found

    /// Puts `matches` into `results`. The search data's copy of a place replaces the one here (it has the place's tags), other
    /// things of the same name at the same spot go, and so do misplaced Overture copies. A place plainly meant goes above
    /// everything but what has exactly the typed name and ranks higher: "Wrigley Field" before "Wrigley Field Parking".
    /// A place far away stays below what is near the user with exactly the typed name, and one that is not widely known also
    /// below what is near with all the typed words ("Durham City Hall" for "city hall").
    static func merge(_ matches: [Match], into results: [SearchResult], words: SearchIndex.QueryWords) -> [SearchResult] {
        guard !matches.isEmpty else { return results }
        let q = fold(words.words.map(SearchIndex.strip))
        var out = results, chosen: [(Match, SearchResult)] = []
        for m in matches {
            let l = m.result
            var payload = l
            func isThis(_ r: SearchResult) -> Bool {
                guard r.kind == .poi || r.kind == .place, r.id & idBit == 0 else { return false }
                if r.osm == l.osm { return true }
                let d = SearchIndex.haversine(r.location, l.location)
                guard d < (m.strong && r.source == "overture" ? 60_000 : 1500) else { return false }
                return m.names.contains(fold(SearchIndex.tokens(r.name)))
            }
            // the same object, or an OpenStreetMap entry of that name right there
            if var mapped = out.first(where: { isThis($0) && ($0.osm == l.osm || (!$0.osm.hasPrefix("o") && SearchIndex.haversine($0.location, l.location) < 150)) }) {
                mapped.score = max(mapped.score, l.score)
                payload = mapped
            }
            out.removeAll(where: isThis)
            chosen.append((m, payload))
        }
        var from = 0
        for (m, r) in chosen {
            let far = (r.distanceM ?? 0) > farM, known = r.rank >= knownRank
            let promoted = m.strong && (m.named || !far)
            var at = from
            if far, let last = out.lastIndex(where: { o in
                guard o.id & idBit == 0, let d = o.distanceM, d <= farM else { return false }
                let name = fold(SearchIndex.tokens(o.name))
                return name == q || (!known && q.allSatisfy(name.contains))
            }) { at = max(at, last + 1) }
            while at < out.count, out[at].score >= r.score && (!promoted || fold(SearchIndex.tokens(out[at].name)) == q) { at += 1 }
            out.insert(r, at: at)
            if !far { from = at + 1 }
        }
        return out
    }
}

/// The table being read in the background, from the moment the finder is made: opening search never waits for it.
final class LandmarksLoad: @unchecked Sendable {
    private let lock = NSLock(), done = DispatchGroup()
    private var table: Landmarks?, finished = false

    init(_ read: @escaping @Sendable () -> Landmarks?) {
        done.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let table = read()
            self.lock.withLock { self.table = table; self.finished = true }
            self.done.leave()
        }
    }

    /// The table if it has been read; never waits.
    var now: Landmarks? { lock.withLock { table } }
    var isReading: Bool { lock.withLock { !finished } }

    func wait() async {
        await withCheckedContinuation { c in done.notify(queue: .global(qos: .userInitiated)) { c.resume() } }
    }
}
