import Foundation
import SQLite3

/// Read-only search over one region's `*.search.sqlite`, or over several shards of the US set at once (search.md, "Shards"): every
/// lookup runs on all files, and the candidates are ranked together, so the order does not depend on how the area was cut.
/// Not thread-safe: use from one queue at a time.
public final class SearchIndex {
    public let parts: [SearchPart]
    public let region: String, osmTimestamp: String
    /// Every state the files have rows of: a typed ", WA" is dropped only when it is one of them.
    public let states: [String]
    private static let candidateLimit = 200
    private static let kindList = Kind.allCases   // index = place.kind

    public convenience init(path: String) throws { self.init(parts: [try SearchPart(path: path)]) }

    /// Shards of one set (their `place.id` and `addr_street.id` never repeat). An index without parts finds nothing.
    public init(parts: [SearchPart]) {
        self.parts = parts
        region = parts.first?.region ?? ""; osmTimestamp = parts.map(\.osmTimestamp).max() ?? ""
        var seen = Set<String>()
        states = parts.flatMap(\.states).filter { seen.insert($0).inserted }
        hasPoiTags = parts.contains(where: \.hasPoiTags); hasTourism = parts.contains(where: \.hasTourism)
        hasSource = parts.contains(where: \.hasSource); hasAddressPoints = parts.contains(where: \.hasAddressPoints)
    }

    /// `work` on every part, each on a thread of its own, results in part order.
    func each<T>(_ work: (SearchPart) throws -> [T]) throws -> [T] {
        if parts.count < 2 { return try parts.first.map(work) ?? [] }
        var out = [Result<[T], Error>?](repeating: nil, count: parts.count)
        out.withUnsafeMutableBufferPointer { b in
            nonisolated(unsafe) let b = b, work = work
            DispatchQueue.concurrentPerform(iterations: b.count) { i in b[i] = Result { try work(parts[i]) } }
        }
        return try out.flatMap { try $0!.get() }
    }

    public func search(_ q: SearchQuery) throws -> SearchResponse { try run(q, maxLimit: 50) }

    /// Every place matching `q` inside `q.bbox`, not only the nearest few: `limit` may be up to 2000 (default 500). For callers that rank
    /// the matches themselves, such as stops along a route (LB-063, along_route.md). A bbox is required; ordering is by distance to
    /// `focus` when given, else by name. Text queries still look at the best 200 text matches inside the box.
    public func places(matching q: SearchQuery) throws -> SearchResponse {
        guard q.bbox != nil else { throw SearchError.invalidQuery("places(matching:) needs a bbox") }
        var q = q
        q.limit = q.limit ?? 500
        return try run(q, maxLimit: 2000)
    }

    private func run(_ q: SearchQuery, maxLimit: Int) throws -> SearchResponse {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let limit = q.limit ?? 10
        guard (1...maxLimit).contains(limit) else { throw SearchError.invalidQuery("limit must be 1...\(maxLimit)") }
        if let f = q.focus, !(-90...90).contains(f.lat) || !(-180...180).contains(f.lon) {
            throw SearchError.invalidQuery("focus out of range")
        }
        if let b = q.bbox, !(b.count == 4 && b[0] <= b[2] && b[1] <= b[3] && b[0] >= -180 && b[2] <= 180
                             && b[1] >= -90 && b[3] <= 90) {
            throw SearchError.invalidQuery("bbox must be [min_lon, min_lat, max_lon, max_lat]")
        }
        var category: StopCategory?
        if let id = q.category {
            guard let c = StopCategories.category(id: id) else { throw SearchError.invalidQuery("unknown category \(id)") }
            category = c
        } else { category = StopCategories.resolve(q.text) }
        let info = SearchResponse.IndexInfo(region: region, osmTimestamp: osmTimestamp)
        func response(_ r: [SearchResult]) -> SearchResponse {
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            return SearchResponse(results: r, meta: .init(computeMs: ms, index: info))
        }
        let poiAllowed = q.kinds.map { $0.isEmpty || $0.contains(.poi) } ?? true
        var out: [SearchResult] = []
        if let cat = category, hasPoiTags, poiAllowed { out = try categoryResults(cat, q, limit) }
        if category == nil || out.count < limit {   // plain text, or fill up a short category list
            let have = Set(out.map(\.id))
            out += try smartResults(q, limit: limit, wide: maxLimit > 50).filter { !have.contains($0.id) }.prefix(limit - out.count)
        }
        if category?.id == "ev_charging" { out.removeAll { ChargerDirectory.isRestricted(osm: $0.osm) } }  // the text fill too
        return response(attachSource(try attachTags(out)))
    }

    /// True when a file has the v1.1 `poi_tag` table (categories, brands, `SearchResult.poi`). Older files still search by text.
    public let hasPoiTags: Bool
    /// True when `poi_tag` has the v1.2 `tourism` column (hotel, motel). Older v1.1 files lack it, so "hotel" falls back to text.
    public let hasTourism: Bool
    /// True when `place` has the v1.3 `source` column (LB-084: places from Overture Maps Places).
    public let hasSource: Bool
    /// True when a file has the v1.4 packed address points (`addr_street`, `addr_fts`).
    public let hasAddressPoints: Bool

    // MARK: text search (name, context, brand)

    private typealias Cand = (r: SearchResult, bm: Double?, rank: Int)   // bm nil: matched only through the brand field

    /// `expand`: also try the joined, split and typo forms of the words when few places match them.
    func textResults(_ q: SearchQuery, limit: Int, expand: Bool = true) throws -> [SearchResult] {
        let words = Self.queryWords(q.text)
        guard let match = Self.matchExpression(words) else { return [] }
        var sql = """
            SELECT p.id, p.kind, p.name, p.context, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id, bm25(place_fts, 10.0, 1.0)
            FROM place_fts JOIN place p ON p.id = place_fts.rowid WHERE place_fts MATCH ?1
            """
        var filter = ""
        if let ks = q.kinds, !ks.isEmpty {
            filter += " AND p.kind IN (\(ks.map { String(Self.kindList.firstIndex(of: $0)!) }.joined(separator: ",")))"
        }
        if q.bbox != nil { filter += " AND p.lon_e7 BETWEEN ?2 AND ?4 AND p.lat_e7 BETWEEN ?3 AND ?5" }
        sql += filter
        // Order by distance to the focus (equirectangular, squared) instead of by bm25: used when bm25 order would
        // cut off the nearest matches (every "Starbucks" has the same bm25).
        let cosLat = cos((q.focus?.lat ?? 0) * .pi / 180)
        let nearOrder = " ORDER BY (p.lat_e7 - ?6) * (p.lat_e7 - ?6) + (p.lon_e7 - ?7) * (p.lon_e7 - ?7) * ?8 LIMIT \(Self.candidateLimit)"
        let bm25Order = " ORDER BY bm25(place_fts, 10.0, 1.0) LIMIT \(Self.candidateLimit)"
        let brandOrder = " ORDER BY p.rank DESC, p.id LIMIT \(Self.candidateLimit)"
        let brandSQL = """
            SELECT p.id, p.kind, p.name, p.context, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id, 0.0
            FROM brand_fts JOIN place p ON p.id = brand_fts.rowid WHERE brand_fts MATCH ?1
            """ + filter

        func fetch(_ sql: String, _ match: String, near: Bool, brand: Bool = false) throws -> [Cand] {
            let full = sql + (near ? nearOrder : brand ? brandOrder : bm25Order)
            var rows: [Cand] = try each { part in
                if brand && !part.hasBrandIndex { return [] }
                return try part.rows(full, bind: { st in
                    bindText(st, 1, match)
                    if let b = q.bbox {
                        for (i, v) in b.enumerated() { sqlite3_bind_int64(st, Int32(2 + i), Int64((v * 1e7).rounded())) }
                    }
                    if near, let f = q.focus {
                        sqlite3_bind_double(st, 6, f.lat * 1e7); sqlite3_bind_double(st, 7, f.lon * 1e7); sqlite3_bind_double(st, 8, cosLat * cosLat)
                    }
                }) { st in (self.result(st, focus: q.focus), brand ? nil : sqlite3_column_double(st, 9), Int(sqlite3_column_int(st, 6))) }
            }
            if parts.count > 1, rows.count > Self.candidateLimit {   // the best of all parts, in the order each part used
                if near { rows.sort { ($0.r.distanceM ?? 0, $0.r.id) < ($1.r.distanceM ?? 0, $1.r.id) } }
                else if brand { rows.sort { ($1.rank, $0.r.id) < ($0.rank, $1.r.id) } }
                else { rows.sort { ($0.bm ?? 0, $0.r.id) < ($1.bm ?? 0, $1.r.id) } }
                rows.removeLast(rows.count - Self.candidateLimit)
            }
            return rows
        }
        // Speed: bm25-sorting every match of a broad query ("durham" matches ~130k NC rows via context) takes
        // hundreds of ms. Try name-only matches first; only if they do not fill the candidate set, run the
        // full name+context query (a superset of the name-only matches).
        func candidates(_ match: String, nameOnly: Bool = false) throws -> [Cand] {
            var cands = try fetch(sql, "name : (\(match))", near: false)
            if cands.count >= Self.candidateLimit, q.focus != nil {
                // The bm25 cut is arbitrary among equal matches: add the nearest ones too.
                let have = Set(cands.map(\.r.id))
                cands += try fetch(sql, "name : (\(match))", near: true).filter { !have.contains($0.r.id) }
            }
            if cands.count < Self.candidateLimit && !nameOnly { cands = try fetch(sql, match, near: false) }
            if parts.contains(where: \.hasBrandIndex) {
                let have = Set(cands.map(\.r.id))
                cands += try fetch(brandSQL, match, near: q.focus != nil, brand: true).filter { !have.contains($0.r.id) }
            }
            return cands
        }
        // Each candidate remembers whether its name is what was typed (isComplete), judged against the words that found it.
        var cands: [Cand] = [], full: [Bool] = [], weight: [Double] = []
        func add(_ words: QueryWords, _ m: String, nameOnly: Bool = false) throws {
            let have = Set(cands.map(\.r.id))
            let more = try candidates(m, nameOnly: nameOnly).filter { !have.contains($0.r.id) }
            let t = words.words.map(Self.strip)
            cands += more; full += more.map { Self.isComplete(name: $0.r.name, t, prefixLast: words.prefixLast) }
            weight += more.map { _ in words.relaxed ? Self.relaxedWeight : 1 }
        }
        try add(words, match)
        // LB-079: the words as typed found nothing, or nothing within 25 km: try joined ("mc donalds"), split ("cookout",
        // "chickfila") and one-typo ("chipolte") forms of the words, built from the index's own vocabulary.
        // Many matches as typed ("starbucks charlotte", "100 n tryon st") mean the words are right and the place is far.
        if expand, cands.isEmpty || (q.focus != nil && cands.count < Self.fewMatches && !cands.contains { ($0.r.distanceM ?? .infinity) <= Self.nearbyM }) {
            for v in try variants(words) { if let m = Self.matchExpression(v) { try add(v, m, nameOnly: true) } }   // readings of a name
        }
        // LB-079: the brand of the places named exactly like the query, when its words differ: "dunkin donuts" also finds the
        // nearer branches named "Dunkin'".
        if hasPoiTags, let b = try brand(of: zip(cands, full).filter { $1 && $0.r.kind == .poi }.map(\.0.r.id)) {
            let bw = Self.queryWords(b + " ")
            let jb = bw.words.map(Self.strip).joined(), jq = words.words.map(Self.strip).joined()
            // only a brand the query starts with or that starts with the query ("Dunkin'" for "dunkin donuts"); not the
            // post offices brought by a post office named "Greensboro"
            if jb != jq, jb.hasPrefix(jq) || jq.hasPrefix(jb), let m = Self.matchExpression(bw) { try add(bw, m) }
        }
        // bm25 is lower-is-better (negative); map to 0..1 within the candidate set. Brand-only matches count as full text matches.
        let bms = cands.compactMap(\.bm)
        let lo = bms.min() ?? 0, hi = bms.max() ?? 0
        // bm25 also counts the length of the context column, so rows with the very same name differ slightly and the
        // 0..1 mapping would turn that noise into a large text difference: a name that is the query (as typed, or
        // completing its last word, ignoring apostrophes and spaces) is a full text match.
        let texts = cands.indices.map { i in weight[i] * (full[i] ? 1 : cands[i].bm.map { hi > lo ? (hi - $0) / (hi - lo) : 1 } ?? 1) }
        // LB-079: branches with the same name get the same text score (the best of them), so distance alone orders them
        var best: [String: Double] = [:]
        let keys = cands.map { Self.tokens($0.r.name).joined(separator: " ") }
        for (k, t) in zip(keys, texts) { best[k] = max(best[k] ?? 0, t) }
        var res = cands.indices.map { i -> SearchResult in
            let c = cands[i]
            var r = c.r
            let text = best[keys[i]]!
            r.score = Self.score(text: text, near: r.distanceM, rank: c.rank)
            return r
        }
        res.sort { ($1.score, $0.name.count, $0.id) < ($0.score, $1.name.count, $1.id) }
        return Array(res.prefix(limit))
    }

    /// Metres: text matches farther than this from the focus send the query on to the joined / split / typo forms.
    private static let nearbyM = 25_000.0
    /// ... unless the words as typed match at least this many places.
    private static let fewMatches = 20
    /// Text score factor of a reading that leaves out typed words, so a place matching every word stays first.
    static let relaxedWeight = 0.6
    /// Words that describe a place rather than name it, besides category words: left out of "chipotle mexican grill".
    static let descriptorWords: Set<String> = ["grill", "kitchen", "express", "restaurant", "restaurants", "cafe", "eatery", "company", "co"]

    /// The most common `brand` among `ids` (POIs whose name is the query), or nil.
    private func brand(of ids: [Int]) throws -> String? {
        guard !ids.isEmpty else { return nil }
        let sql = "SELECT brand, count(*) FROM poi_tag WHERE id IN (\(ids.prefix(200).map(String.init).joined(separator: ","))) "
            + "AND brand != '' GROUP BY brand"
        var n: [String: Int] = [:]
        for (b, c) in try each({ p in p.hasPoiTags ? try p.rows(sql) { (Self.text($0, 0), Int(sqlite3_column_int64($0, 1))) } : [] }) { n[b, default: 0] += c }
        return n.min { ($1.value, $0.key) < ($0.value, $1.key) }?.key
    }

    // MARK: joined, split and typo forms (LB-079)

    /// Document count of each of `terms` that is an index term.
    func termCounts(_ terms: Set<String>) -> [String: Int] {
        guard !terms.isEmpty else { return [:] }
        let list = terms.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }.joined(separator: ",")
        return summed(vocab: "lb_vocab", of: "place_fts", "SELECT term, doc FROM temp.lb_vocab WHERE term IN (\(list))")
    }

    /// Index terms starting with `first`, with lengths in `lengths`, and their document counts (at most `limit` per file), in term order.
    func terms(startingWith first: String, lengths: ClosedRange<Int>, limit: Int = 100_000, addresses: Bool = false) -> [(String, Int)] {
        let table = addresses ? "lb_addr_vocab" : "lb_vocab"
        let next = String(first.dropLast()) + String(UnicodeScalar(first.unicodeScalars.last!.value + 1)!)
        return summed(vocab: table, of: addresses ? "addr_fts" : "place_fts",
                      "SELECT term, doc FROM temp.\(table) WHERE term >= ?1 AND term < ?2 AND length(term) BETWEEN ?3 AND ?4 LIMIT \(limit)") { st in
            bindText(st, 1, first); bindText(st, 2, next)
            sqlite3_bind_int(st, 3, Int32(lengths.lowerBound)); sqlite3_bind_int(st, 4, Int32(lengths.upperBound))
        }.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    private func summed(vocab: String, of fts: String, _ sql: String, bind: (OpaquePointer?) -> Void = { _ in }) -> [String: Int] {
        let rows: [(String, Int)] = (try? each { p in
            if fts == "addr_fts" && !p.hasAddressPoints { return [] }
            return p.vocab(vocab, of: fts) ? try p.rows(sql, bind: bind) { (Self.text($0, 0), Int(sqlite3_column_int64($0, 1))) } : []
        }) ?? []
        return Dictionary(rows, uniquingKeysWith: +)
    }

    /// Other readings of the typed words, best first, at most 6: adjacent words joined ("mc donalds" -> "mcdonalds"), a word
    /// split into 2 or 3 index terms in a row ("cookout" -> "cook out", "chickfila" -> "chick fil a"), and a word that is no
    /// index term replaced by the most used terms with the same first two letters one edit away ("chipolte" -> "chipotle"; two
    /// edits from 8 letters; for the word being typed, a term that starts one edit away).
    func variants(_ q: QueryWords) throws -> [QueryWords] {
        let ws = q.words.map(Self.strip)
        guard !ws.isEmpty, ws.allSatisfy({ $0.count <= 24 }) else { return [] }
        var out: [QueryWords] = []
        func with(_ i: Int, _ n: Int, _ repl: [String]) -> QueryWords {
            var w = q.words; w.replaceSubrange(i..<(i + n), with: repl); return QueryWords(words: w, prefixLast: q.prefixLast)
        }
        for i in 0..<max(0, ws.count - 1) { out.append(with(i, 2, [ws[i] + ws[i + 1]])) }
        // initials typed without dots: "pf changs" -> "p f changs" (P.F. Chang's)
        for (i, w) in ws.enumerated() where ws.count > 1 && (2...3).contains(w.count) && w.allSatisfy(\.isLetter) {
            out.append(with(i, 1, [w.map(String.init).joined(separator: "'")]))
        }
        // a name plus words describing it: "popeyes chicken", "starbucks coffee", "chipotle mexican grill" -> the name alone
        var keep = ws.count
        while keep > 1, Self.descriptorWords.contains(ws[keep - 1]) || StopCategories.resolve(ws[keep - 1]) != nil { keep -= 1 }
        if keep < ws.count {
            out.append(QueryWords(words: Array(q.words.prefix(keep)), prefixLast: false, relaxed: true))
        }
        // splits: each piece an index term; the last piece of the word being typed may be the start of one
        var subs = Set<String>()
        for w in ws where w.count >= 5 {
            let c = Array(w)
            for a in 0..<c.count { for b in (a + 1)...c.count { subs.insert(String(c[a..<b])) } }
        }
        let known = termCounts(subs)
        for (i, w) in ws.enumerated() where w.count >= 5 {
            let c = Array(w), typing = q.prefixLast && i == ws.count - 1
            func ok(_ s: String, last: Bool) -> Bool {
                known[s] != nil || (last && typing && s.count >= 2 && !terms(startingWith: s, lengths: s.count...40, limit: 1).isEmpty)
            }
            var segs: [(pieces: [String], score: Int)] = []
            for a in 1..<c.count {
                let p1 = String(c[..<a]), rest = String(c[a...])
                guard known[p1] != nil else { continue }
                if ok(rest, last: true) {
                    segs.append(([p1, rest], min(known[p1]!, known[rest] ?? 1)))
                }
                let r = Array(rest)
                for b in 1..<max(1, r.count) {
                    let p2 = String(r[..<b]), p3 = String(r[b...])
                    guard p1.count > 1, p2.count > 1, known[p2] != nil, ok(p3, last: true) else { continue }   // only the last piece may be 1 letter
                    segs.append(([p1, p2, p3], min(known[p1]!, known[p2]!, known[p3] ?? 1)))
                }
            }
            // the 2 readings whose rarest piece is most used: "chick fil a" (177), not "chick fila"
            // pieces are joined with an apostrophe, so matchExpression matches them as a phrase: "cook out", "chick fil a"
            for sg in segs.sorted(by: { ($0.score, $1.pieces.count) > ($1.score, $0.pieces.count) }).prefix(2) {
                out.append(with(i, 1, [sg.pieces.joined(separator: "'")]))
            }
        }
        // one typo: words of 4+ letters that are not index terms (or, being typed, start no term)
        let counts = termCounts(Set(ws.filter { $0.count >= 4 }))
        for (i, w) in ws.enumerated() where w.count >= 4 {
            let typing = q.prefixLast && i == ws.count - 1
            if counts[w] != nil || (typing && !terms(startingWith: w, lengths: w.count...40, limit: 1).isEmpty) { continue }
            let maxEdits = w.count >= 8 ? 2 : 1
            var fixes: [(String, Int, Int)] = []   // term, edits, docs
            for (t, n) in terms(startingWith: String(w.prefix(2)), lengths: (w.count - maxEdits)...(typing ? 40 : w.count + maxEdits)) {
                var d = Self.editDistance(w, t)
                if typing { for k in [w.count - 1, w.count, w.count + 1] where k > 0 && k <= t.count { d = min(d, Self.editDistance(w, String(t.prefix(k)))) } }
                if d <= maxEdits { fixes.append((t, d, n)) }
            }
            fixes.sort { ($0.1, -$0.2, $0.0) < ($1.1, -$1.2, $1.0) }
            for f in fixes.prefix(2) { out.append(with(i, 1, [f.0])) }
        }
        return Array(out.prefix(6))
    }

    /// Optimal string alignment distance (Levenshtein plus adjacent transpositions).
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }

    private static func score(text: Double, near: Double?, rank: Int) -> Double {
        let n = near.map { 1 / (1 + $0 / 1000 / 10) } ?? 0.5
        return 0.5 * text + 0.3 * n + 0.2 * Double(rank) / 100
    }

    private func result(_ st: OpaquePointer?, focus: Coordinate?) -> SearchResult {
        let loc = Coordinate(lat: Double(sqlite3_column_int64(st, 4)) / 1e7, lon: Double(sqlite3_column_int64(st, 5)) / 1e7)
        var r = SearchResult(id: Int(sqlite3_column_int64(st, 0)), kind: Self.kindList[Int(sqlite3_column_int(st, 1))],
                             name: Self.text(st, 2), context: Self.text(st, 3), location: loc,
                             distanceM: focus.map { Self.haversine($0, loc) }, score: 0,
                             osm: Self.text(st, 7) + String(sqlite3_column_int64(st, 8)))
        r.rank = Int(sqlite3_column_int(st, 6))
        return r
    }

    // MARK: category search

    /// Nearest (or, without focus, highest-ranked) places of one category. Looks in a growing box around the focus
    /// and stops when the box holds `limit` results that are all inside the box's inscribed circle.
    func categoryResults(_ cat: StopCategory, _ q: SearchQuery, _ limit: Int) throws -> [SearchResult] {
        func quoted(_ v: [String]) -> String { v.map { "'" + $0 + "'" }.joined(separator: ",") }   // values come from the static table
        func sql(_ part: SearchPart) -> String? {
            var terms: [String] = []
            if !cat.amenities.isEmpty { terms.append("t.amenity IN (\(quoted(cat.amenities)))") }
            if !cat.shops.isEmpty { terms.append("t.shop IN (\(quoted(cat.shops)))") }
            if !cat.tourisms.isEmpty && part.hasTourism { terms.append("t.tourism IN (\(quoted(cat.tourisms)))") }
            if !cat.cuisines.isEmpty {
                let any = cat.cuisines.map { "instr(';' || replace(t.cuisine, ' ', '') || ';', ';\($0);') > 0" }.joined(separator: " OR ")
                terms.append("(t.amenity IN (\(quoted(StopCategories.cuisineAmenities))) AND (\(any)))")
            }
            if !cat.nameWords.isEmpty {   // LB-079: food places named "... Sushi", "Thai ..." without a cuisine tag
                let words = cat.nameWords.map { "\"\($0)\"" }.joined(separator: " OR ")
                terms.append("(t.amenity IN (\(quoted(StopCategories.cuisineAmenities))) AND t.id IN (SELECT rowid FROM place_fts WHERE place_fts MATCH 'name : (\(words))'))")
            }
            guard part.hasPoiTags, !terms.isEmpty else { return nil }
            return """
                SELECT p.id, p.kind, p.name, p.context, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id
                FROM poi_tag t JOIN place p ON p.id = t.id
                WHERE (\(terms.joined(separator: " OR "))) AND p.lon_e7 BETWEEN ?1 AND ?3 AND p.lat_e7 BETWEEN ?2 AND ?4
                """
        }
        func fetch(_ box: [Double]) throws -> [SearchResult] {
            try each { part in
                guard let sql = sql(part) else { return [] }
                return try part.rows(sql, bind: { st in
                    for (i, v) in box.enumerated() { sqlite3_bind_int64(st, Int32(1 + i), Int64((v * 1e7).rounded())) }
                }) { self.result($0, focus: q.focus) }
            }
        }
        let user = q.bbox ?? [-180, -90, 180, 90]
        func order(_ rs: [SearchResult]) -> [SearchResult] {
            // a charger tagged as not for public use is no place to send a driver (a search by its name still finds it)
            var rs = cat.id == "ev_charging" ? rs.filter { !ChargerDirectory.isRestricted(osm: $0.osm) } : rs
            for i in rs.indices {
                rs[i].category = cat.id
                rs[i].score = Self.score(text: 1, near: rs[i].distanceM, rank: 30)
            }
            if q.focus != nil { rs.sort { ($0.distanceM!, $0.id) < ($1.distanceM!, $1.id) } }
            else { rs.sort { ($0.name, $0.id) < ($1.name, $1.id) } }
            return Array(rs.prefix(limit))
        }
        if let f = q.focus {
            for half in [0.25, 1.0] {   // degrees of latitude: about 28 km, then 111 km
                let box = [max(user[0], f.lon - half), max(user[1], f.lat - half), min(user[2], f.lon + half), min(user[3], f.lat + half)]
                guard box[0] <= box[2], box[1] <= box[3] else { continue }
                let found = order(try fetch(box))
                let inscribed = half * 111_000 * cos(f.lat * .pi / 180)   // metres from focus to the nearest box edge
                if found.count >= limit, found.last!.distanceM! <= inscribed { return found }
            }
        }
        return order(try fetch(user))
    }

    // MARK: parks (the Walk tile)

    /// What the data calls a park: OSM `leisure` values, and Overture's basic categories (search.md, "Parks").
    static let parkDetails = ["leisure=park", "leisure=garden", "leisure=nature_reserve", "leisure=dog_park", "overture=park",
                              "overture=national_park", "overture=state_park", "overture=dog_park", "overture=garden", "overture=botanical_garden",
                              "overture=nature_preserve", "overture=nature_reserve"]
    /// Names that say a "park" is not one to walk in.
    private static let notParks = ["parking", "park and ride", "park & ride", "rv park", "mobile home", "trailer", "business park", "office park",
                                   "industrial park", "apartments", "self storage"]

    /// Named parks, gardens and nature reserves within `withinM` metres of a point, nearest first. Found by what the data says
    /// a place is (`place.detail`), not by its name, so "Duke Gardens" counts and "Park Avenue Deli" does not. One park that is
    /// in the data twice (OpenStreetMap and Overture, or several pieces) is listed once.
    public func parks(near c: Coordinate, withinM: Double, limit: Int = 12) throws -> [SearchResult] {
        let dLat = withinM / 111_195, dLon = dLat / max(cos(c.lat * .pi / 180), 0.05)
        let details = Self.parkDetails.map { "'" + $0 + "'" }.joined(separator: ",")   // values come from the static list
        let sql = """
            SELECT id, kind, name, context, lat_e7, lon_e7, rank, osm_type, osm_id FROM place
            WHERE kind = 3 AND lat_e7 BETWEEN ?1 AND ?2 AND lon_e7 BETWEEN ?3 AND ?4 AND detail IN (\(details))
            """
        let found: [SearchResult] = try each { p in
            try p.rows(sql, bind: { st in
                for (i, v) in [c.lat - dLat, c.lat + dLat, c.lon - dLon, c.lon + dLon].enumerated() { sqlite3_bind_int64(st, Int32(i + 1), Int64((v * 1e7).rounded())) }
            }) { self.result($0, focus: c) }
        }
        let near = found.filter { r in
            let name = r.name.lowercased()
            return r.distanceM! <= withinM && !Self.notParks.contains { name.contains($0) }
        }
        // OpenStreetMap first, then the nearest, so the copy kept of a park listed twice is the mapped one
        let sorted = near.sorted { ($0.osm.hasPrefix("o") ? 1 : 0, $0.distanceM!, $0.id) < ($1.osm.hasPrefix("o") ? 1 : 0, $1.distanceM!, $1.id) }
        var kept: [(r: SearchResult, name: [String])] = []
        for r in sorted {
            let name = Self.tokens(r.name)
            if kept.contains(where: { k in
                let d = Self.haversine(k.r.location, r.location)
                return d < 40 || (d < Self.samePark_m && (name.starts(with: k.name) || k.name.starts(with: name)))
            }) { continue }
            kept.append((r, name))
        }
        // When there is more than fits: names that say park before the small beds and lawns inside one, and within each,
        // OpenStreetMap before Overture, whose "parks" include misspellings and events ("Millienum Park").
        func rank(_ r: SearchResult) -> Int { (Self.saysPark(r.name) ? 0 : 2) + (r.osm.hasPrefix("o") ? 1 : 0) }
        func nearestFirst(_ a: SearchResult, _ b: SearchResult) -> Bool { (a.distanceM!, a.id) < (b.distanceM!, b.id) }
        let chosen = kept.map(\.r).sorted { (rank($0), $0.distanceM!, $0.id) < (rank($1), $1.distanceM!, $1.id) }.prefix(limit)
        return attachSource(chosen.sorted(by: nearestFirst))
    }

    /// "Millennium Park", "Duke Gardens", "Eno River Preserve": a name that says a place to walk, not one bed or lawn inside it.
    private static func saysPark(_ name: String) -> Bool {
        !Set(tokens(name)).isDisjoint(with: ["park", "gardens", "preserve", "reserve", "greenway", "commons", "forest"])
    }

    /// Two entries with the same name this close are one park: its outline and its centre can be far apart.
    private static let samePark_m = 600.0

    // MARK: reverse lookup

    /// The door nearest to a point, from the address points and OSM's address rows, or nil when there is none within `withinM` metres.
    public func nearestAddress(to c: Coordinate, withinM: Double = 150) throws -> SearchResult? {
        let dLat = withinM / 111_195, dLon = dLat / max(cos(c.lat * .pi / 180), 0.05)
        let found: [SearchResult] = try each { p in
            var out = try p.rows("""
                SELECT id, kind, name, context, lat_e7, lon_e7, rank, osm_type, osm_id FROM place
                WHERE kind = 0 AND lat_e7 BETWEEN ?1 AND ?2 AND lon_e7 BETWEEN ?3 AND ?4
                """, bind: { st in
                for (i, v) in [c.lat - dLat, c.lat + dLat, c.lon - dLon, c.lon + dLon].enumerated() { sqlite3_bind_int64(st, Int32(i + 1), Int64(v * 1e7)) }
            }) { self.result($0, focus: c) }
            guard p.hasAddressPoints else { return out }
            // a row's position is the south-west corner of its points: streets starting up to 0.2 degrees away can reach the point
            let reach = 20_000, la = Int(c.lat * 1e5), lo = Int(c.lon * 1e5), y = Int(dLat * 1e5) + 1, x = Int(dLon * 1e5) + 1
            out += try p.rows("""
                SELECT id, name, context, lat_e5, lon_e5, points FROM addr_street
                WHERE lat_e5 BETWEEN \(la - reach) AND \(la + y) AND lon_e5 BETWEEN \(lo - reach) AND \(lo + x)
                """) { st -> SearchResult? in
                let lat0 = Int(sqlite3_column_int64(st, 3)), lon0 = Int(sqlite3_column_int64(st, 4))
                guard let blob = sqlite3_column_blob(st, 5),
                      let n = Self.nearestPoint(UnsafeRawBufferPointer(start: blob, count: Int(sqlite3_column_bytes(st, 5))), to: (la - lat0, lo - lon0), within: (y, x)) else { return nil }
                let id = Int(sqlite3_column_int64(st, 0)), loc = Coordinate(lat: Double(lat0 + n.lat) / 1e5, lon: Double(lon0 + n.lon) / 1e5)
                var r = SearchResult(id: (1 << 50) | (id << 24) | (n.number & 0xFFFFFF), kind: .address, name: "\(n.number) \(Self.text(st, 1))", context: Self.text(st, 2),
                                     location: loc, distanceM: Self.haversine(c, loc), score: 0, osm: "a\(id)/\(n.number)")
                r.attribution = p.credit
                return r
            }
            return out
        }
        return found.filter { $0.distanceM! <= withinM }.min { ($0.distanceM!, $0.id) < ($1.distanceM!, $1.id) }
    }

    /// The point of a packed street closest to `target`, among those inside the box `within` around it (1e-5 degrees from the row's corner).
    private static func nearestPoint(_ b: UnsafeRawBufferPointer, to target: (Int, Int), within: (Int, Int)) -> (number: Int, lat: Int, lon: Int)? {
        var i = 0, number = 0, best: (number: Int, lat: Int, lon: Int)?, bestD = Int.max
        func next() -> Int? {
            var v = 0, s = 0
            while i < b.count, s < 56 { let c = b[i]; i += 1; v |= Int(c & 0x7F) << s; if c & 0x80 == 0 { return v }; s += 7 }
            return nil
        }
        while let n = next(), let la = next(), let lo = next() {
            number += n
            let y = abs(la - target.0), x = abs(lo - target.1)
            if y <= within.0, x <= within.1, y * y + x * x < bestD { bestD = y * y + x * x; best = (number, la, lo) }
        }
        return best
    }

    // MARK: POI tags

    private func attachTags(_ results: [SearchResult]) throws -> [SearchResult] {
        let ids = results.filter { $0.kind == .poi }.map { String($0.id) }.joined(separator: ",")
        guard hasPoiTags, !ids.isEmpty else { return results }
        func opt(_ st: OpaquePointer?, _ i: Int32) -> String? { let s = Self.text(st, i); return s.isEmpty ? nil : s }
        let rows: [(Int, PoiTags)] = (try? each { p in
            guard p.hasPoiTags else { return [] }
            return try p.rows("SELECT id, amenity, shop, cuisine, brand, brand_wikidata, \(p.hasTourism ? "tourism" : "''") FROM poi_tag WHERE id IN (\(ids))") { st in
                (Int(sqlite3_column_int64(st, 0)), PoiTags(amenity: opt(st, 1), shop: opt(st, 2), cuisine: opt(st, 3), brand: opt(st, 4), brandWikidata: opt(st, 5), tourism: opt(st, 6)))
            }
        }) ?? []
        let tags = Dictionary(rows, uniquingKeysWith: { a, _ in a })
        return results.map { var r = $0; if r.kind == .poi { r.poi = tags[r.id] }; return r }
    }

    /// v1.3: `source` and, for Overture places, the credit line (providers from `overture_place`).
    private func attachSource(_ results: [SearchResult]) -> [SearchResult] {
        let list = results.filter { $0.kind == .poi }.map { String($0.id) }.joined(separator: ",")
        guard hasSource, !list.isEmpty else { return results }
        let rows: [(Int, (String, [String]))] = (try? each { p in
            guard p.hasSource else { return [] }
            let sql = p.hasOvertureTable
                ? "SELECT p.id, p.source, coalesce(o.datasets, '') FROM place p LEFT JOIN overture_place o ON o.id = p.id WHERE p.id IN (\(list)) AND p.source != 'osm'"
                : "SELECT id, source, '' FROM place WHERE id IN (\(list)) AND source != 'osm'"
            return try p.rows(sql) { (Int(sqlite3_column_int64($0, 0)), (Self.text($0, 1), Self.text($0, 2).split(separator: ";").map(String.init))) }
        }) ?? []
        let found = Dictionary(rows, uniquingKeysWith: { a, _ in a })
        return results.map { r in
            guard let (src, datasets) = found[r.id] else { return r }
            var r = r
            r.source = src
            if src == "overture" { r.attribution = DataLicenses.credit(datasets: datasets) }
            return r
        }
    }

    // MARK: query parsing

    static let abbreviations: [String: [String]] = [
        "st": ["street"], "rd": ["road"], "ave": ["avenue"], "av": ["avenue"], "blvd": ["boulevard"], "dr": ["drive"],
        "hwy": ["highway"], "ln": ["lane"], "ct": ["court"], "pl": ["place"], "pkwy": ["parkway"], "cir": ["circle"],
        "trl": ["trail"], "ter": ["terrace"], "n": ["north"], "s": ["south"], "e": ["east"], "w": ["west"],
        "ne": ["northeast"], "nw": ["northwest"], "se": ["southeast"], "sw": ["southwest"],
        "xing": ["crossing"], "cv": ["cove"], "pt": ["point"], "trce": ["trace"], "sq": ["square"], "expy": ["expressway"],
        "fwy": ["freeway"], "ext": ["extension"], "hts": ["heights"], "rdg": ["ridge"], "crk": ["creek"], "wds": ["woods"],
        "byp": ["bypass"], "mt": ["mount"], "ft": ["fort"], "wy": ["way"], "gtwy": ["gateway"], "gtway": ["gateway"], "plz": ["plaza"], "aly": ["alley"],
        "vw": ["view"], "vlg": ["village"], "spgs": ["springs"], "cswy": ["causeway"], "jct": ["junction"], "hls": ["hills"], "lk": ["lake"],
        "tpke": ["turnpike"], "rte": ["route"], "mdw": ["meadow"], "mdws": ["meadows"], "lndg": ["landing"], "hbr": ["harbor"],
    ]

    /// The typed text as words, lowercased and without diacritics. Apostrophes stay inside a word ("mcdonald's"; curly ones are
    /// straightened) so the word can be matched both as the index splits it ("mcdonald" "s") and joined ("mcdonalds").
    public struct QueryWords: Equatable {
        public var words: [String]
        public var prefixLast: Bool
        /// A reading without some of the typed words ("popeyes" for "popeyes chicken"): its matches score lower.
        public var relaxed = false
    }

    static let apostrophes: Set<Character> = ["'", "\u{2019}", "\u{2018}", "\u{02BC}", "`"]

    static func queryWords(_ text: String) -> QueryWords {
        let folded = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber && !apostrophes.contains($0) })
            .map { String($0.map { apostrophes.contains($0) ? "'" : $0 }).trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
            .filter { !$0.isEmpty }
        return QueryWords(words: words, prefixLast: !(folded.last?.isWhitespace ?? false))
    }

    static func strip(_ w: String) -> String { w.replacingOccurrences(of: "'", with: "") }

    /// Lowercase words without diacritics or apostrophes: "McDonald's" -> ["mcdonalds"], "Chick-fil-A" -> ["chick", "fil", "a"].
    static func tokens(_ text: String) -> [String] {
        guard text.utf8.allSatisfy({ $0 < 128 }) else { return queryWords(text).words.map(strip) }
        // ASCII fast path (most names; called for every candidate): same result without Foundation folding
        var out: [String] = [], cur: [UInt8] = []
        for b in text.utf8 {
            switch b {
            case 48...57, 97...122: cur.append(b)
            case 65...90: cur.append(b + 32)
            case 39, 96: continue   // apostrophes join
            default: if !cur.isEmpty { out.append(String(decoding: cur, as: UTF8.self)); cur.removeAll(keepingCapacity: true) }
            }
        }
        if !cur.isEmpty { out.append(String(decoding: cur, as: UTF8.self)) }
        return out
    }

    /// True when `name` is what the user typed: the same words, the last one possibly still being typed ("chipot" ->
    /// "Chipotle"), ignoring apostrophes, or the same letters ignoring spaces ("cookout" -> "Cook Out", "chickf" -> "Chick-fil-A").
    static func isComplete(name: String, _ q: QueryWords) -> Bool { isComplete(name: name, q.words.map(strip), prefixLast: q.prefixLast) }

    /// "and" is left out when there are other words: names spell it "&", which the index drops ("noodles and company").
    static func withoutAnd(_ words: [String]) -> [String] {
        let w = words.filter { $0 != "and" }
        return w.isEmpty ? words : w
    }

    static func isComplete(name: String, _ t: [String], prefixLast: Bool) -> Bool {
        func long(_ w: [String]) -> [String] { withoutAnd(w).map { abbreviations[$0]?.first ?? $0 } }   // "st" = "street"
        let n = long(tokens(name)), typed = withoutAnd(t)
        let t = prefixLast ? long(Array(typed.dropLast())) + typed.suffix(1) : long(typed)   // the word being typed stays as is
        guard !n.isEmpty, !t.isEmpty else { return false }
        if n == t { return true }
        if prefixLast, n.count == t.count, n.dropLast() == t.dropLast(), n.last!.hasPrefix(t.last!) { return true }
        let jn = n.joined(), jt = t.joined()
        // one word typed for several ("chickf" -> Chick-fil-A), longer than the name's first word ("durham" is no Durham Station)
        return jn == jt || (prefixLast && t.count == 1 && jn.hasPrefix(jt) && jt.count > n[0].count)
    }

    /// FTS5 MATCH expression, or nil for empty text. Every token ANDed; last token is a prefix unless the text ends with a space.
    static func matchExpression(_ text: String) -> String? { matchExpression(queryWords(text)) }

    static func matchExpression(_ q: QueryWords) -> String? {
        let words = withoutAnd(q.words)
        guard !words.isEmpty else { return nil }
        let prefixLast = q.prefixLast
        // A lone 1-character prefix ("d*") has no prefix index and matches ~everything (~500 ms): no results yet.
        if prefixLast && words.count == 1 && strip(words[0]).count == 1 { return nil }
        let groups = words.enumerated().map { i, w -> String in
            let t = strip(w)
            let star = (prefixLast && i == words.count - 1) ? "*" : ""
            // a prefix term already covers expansions that start with it ("st"* matches street)
            var more = (abbreviations[t] ?? []).filter { star.isEmpty || !$0.hasPrefix(t) }
            if t == "st", i < words.count - 1 { more.append("saint") }   // "100 st clair st": a saint when a name follows
            var alts = ["\"\(t)\"\(star)"] + more.map { "\"\($0)\"" }
            // LB-079: the index splits names at apostrophes ("Wendy's" is wendy + s). A word typed with apostrophes also matches
            // its pieces in a row; one typed without ("wendys") also matches "wendy s". A 1-letter last piece is never a prefix
            // term ("s"* scans every term starting with s).
            let parts = w.split(separator: "'").map(String.init)
            if parts.count > 1 {
                alts.append("\"\(parts.joined(separator: " "))\"" + (parts.last!.count >= 2 ? star : ""))
            } else if t.count >= 3, t.hasSuffix("s"), t.allSatisfy(\.isLetter) {
                alts.append("\"\(t.dropLast()) s\"")
            }
            return alts.count == 1 ? alts[0] : "(" + alts.joined(separator: " OR ") + ")"
        }
        return groups.joined(separator: " AND ")
    }

    static func text(_ st: OpaquePointer?, _ i: Int32) -> String {
        sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
    }

    static func haversine(_ a: Coordinate, _ b: Coordinate) -> Double {
        let r = 6_371_000.0, p = Double.pi / 180
        let dLat = (b.lat - a.lat) * p, dLon = (b.lon - a.lon) * p
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.lat * p) * cos(b.lat * p) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}
