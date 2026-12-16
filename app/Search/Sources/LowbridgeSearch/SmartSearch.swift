import Foundation
import SQLite3

/// What people type around the name they are looking for: a state, a town, a unit number, a house number that is not in the
/// data (search quality, results/ww/search-quality.md). `SearchIndex` searches the words as typed first; the readings here are
/// added to, or tried after, that.
extension SearchIndex {
    /// US state of a region id ("north-carolina"), as typed: its code and its name.
    static let stateCodes: [String: String] = [
        "alabama": "al", "alaska": "ak", "arizona": "az", "arkansas": "ar", "california": "ca", "colorado": "co", "connecticut": "ct",
        "delaware": "de", "district-of-columbia": "dc", "florida": "fl", "georgia": "ga", "hawaii": "hi", "idaho": "id", "illinois": "il",
        "indiana": "in", "iowa": "ia", "kansas": "ks", "kentucky": "ky", "louisiana": "la", "maine": "me", "maryland": "md",
        "massachusetts": "ma", "michigan": "mi", "minnesota": "mn", "mississippi": "ms", "missouri": "mo", "montana": "mt",
        "nebraska": "ne", "nevada": "nv", "new-hampshire": "nh", "new-jersey": "nj", "new-mexico": "nm", "new-york": "ny",
        "north-carolina": "nc", "north-dakota": "nd", "ohio": "oh", "oklahoma": "ok", "oregon": "or", "pennsylvania": "pa",
        "rhode-island": "ri", "south-carolina": "sc", "south-dakota": "sd", "tennessee": "tn", "texas": "tx", "utah": "ut",
        "vermont": "vt", "virginia": "va", "washington": "wa", "west-virginia": "wv", "wisconsin": "wi", "wyoming": "wy",
    ]

    private static let unitPattern = try! NSRegularExpression(
        pattern: #"(?:[,\s]+(?:ste|suite|unit|apt|apartment|bldg|building|room|rm)\.?\s*#?\s*(?:[a-z]?-?\d[\w-]*|[a-z])|[,\s]*#\s*[\w-]*)\s*$"#,
        options: [.caseInsensitive])

    /// The text without a trailing unit ("Ste 105", "#4"), country, ZIP+4 extension, and without the state when it follows a comma.
    static func cleanText(_ text: String, region: String) -> String {
        var t = text
        func drop(_ pattern: String) {
            guard let r = t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return }
            var c = t; c.removeSubrange(r)
            if c.contains(where: { $0.isLetter }) { t = c }
        }
        drop(#"[,\s]+(usa|u\.s\.a\.?|united states( of america)?)\s*$"#)
        drop(#"(?<=\b\d{5})-\d{0,4}\s*$"#)
        if let code = stateCodes[region] {
            let name = region.replacingOccurrences(of: "-", with: " ")
            drop(#",\s*(\#(code)|\#(name)|\#(code.map(String.init).joined(separator: #"\.?"#))\.?)(?=[,\s]*(\d{5})?\s*$)"#)
        }
        // a unit only after a house number: "Unit 2 Brewing" is a name
        if t.first?.isNumber == true, let m = unitPattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let r = Range(m.range, in: t), t[..<r.lowerBound].split(separator: " ").count >= 2 {
            t.removeSubrange(r)
        }
        // "addr, Durham, NC 27705": the unit may sit before the town
        if t.first?.isNumber == true, t.contains(",") {
            drop(#"\s+(ste|suite|unit|apt)\.?\s*#?\s*[a-z]?-?\d[\w-]*(?=\s*,)"#)
            drop(#"\s*#\s*[\w-]+(?=\s*,)"#)
        }
        return t
    }

    /// A town named at the end of the words ("sweet talk cafe apex", "coffee in chapel hill"), and the words before it.
    struct TownSplit { var rest: [String]; var town: Coordinate; var townWords: [String]; var preposition: Bool }

    func townSplit(_ words: [String], focus: Coordinate?) -> TownSplit? {
        var w = words
        var zip: String?
        if w.count > 1, let l = w.last, l.count == 5, l.allSatisfy(\.isNumber) { zip = l; w.removeLast() }
        if let code = Self.stateCodes[region] {
            let name = region.split(separator: "-").map(String.init)
            if w.count > 1, w.last == code { w.removeLast() } else if w.count > name.count, Array(w.suffix(name.count)) == name { w.removeLast(name.count) }
        }
        _ = zip
        for n in stride(from: min(3, w.count - 1), through: 1, by: -1) {
            let tail = w.suffix(n).map(Self.strip)
            guard let c = townCentre(Array(tail), focus: focus) else { continue }
            var rest = Array(w.dropLast(n)), prep = false
            if rest.count > 1, ["in", "near", "at", "around"].contains(rest.last!) { rest.removeLast(); prep = true }
            guard !rest.isEmpty else { continue }
            return TownSplit(rest: rest, town: c, townWords: Array(tail), preposition: prep)
        }
        return nil
    }

    /// Centre of the most important settlement with exactly this name, the nearest to `focus` among equals.
    func townCentre(_ tokens: [String], focus: Coordinate?) -> Coordinate? {
        // no town is called "Rd", "Street" or "27701", and matching those words means reading a large part of the index
        if tokens.allSatisfy({ Self.streetWords.contains($0) || $0.allSatisfy(\.isNumber) }) { return nil }
        guard let m = Self.matchExpression(QueryWords(words: tokens, prefixLast: false)) else { return nil }
        let sql = """
            SELECT p.name, p.lat_e7, p.lon_e7, p.rank FROM place_fts CROSS JOIN place p ON p.id = place_fts.rowid
            WHERE place_fts MATCH ?1 AND p.kind = 2 AND p.detail IN ('city', 'town', 'village', 'suburb', 'hamlet') LIMIT 300
            """
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_text(st, 1, "name : (\(m))", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        var best: (c: Coordinate, rank: Int, d: Double)?
        while sqlite3_step(st) == SQLITE_ROW {
            guard Self.tokens(Self.text(st, 0)) == tokens else { continue }
            let c = Coordinate(lat: Double(sqlite3_column_int64(st, 1)) / 1e7, lon: Double(sqlite3_column_int64(st, 2)) / 1e7)
            let rank = Int(sqlite3_column_int(st, 3)), d = focus.map { Self.haversine($0, c) } ?? 0
            if best.map({ (rank, -d) > ($0.rank, -$0.d) }) ?? true { best = (c, rank, d) }
        }
        return best?.c
    }

    /// Ordinary search with the readings above. `category` results for "coffee in raleigh" come from here too.
    func smartResults(_ q: SearchQuery, limit: Int, wide: Bool) throws -> [SearchResult] {
        var q0 = q
        q0.text = Self.cleanText(q.text, region: region)
        var words = Self.queryWords(q0.text)
        let plain = words.words.map(Self.strip)
        guard !plain.isEmpty else { return [] }
        // "123 main st": the street type is finished, and st* would match nearly every street in the index
        if words.prefixLast, plain.count >= 3, Self.houseNumber(plain[0]) != nil, let l = plain.last, l.count >= 2, Self.abbreviations[l] != nil {
            words.prefixLast = false
            q0.text += " "
        }

        // "coffee in raleigh", "pharmacy cary": a stop category around a town
        let readings = q.readings ?? true
        if readings, hasPoiTags, plain.count >= 2, q.kinds.map({ $0.isEmpty || $0.contains(.poi) }) ?? true,
           Self.startsWithCategory(plain),
           let split = townSplit(words.words, focus: q.focus),
           let cat = StopCategories.resolve(split.rest.joined(separator: " ")) {
            var near = q0
            near.focus = split.town
            var found = try categoryResults(cat, near, limit)
            found.removeAll { Self.haversine(split.town, $0.location) > 40_000 }
            if !found.isEmpty {
                // without "in" / "near" a place may really be called that ("Pizza Cary"): it stays first
                var named = split.preposition ? [] : try textResults(q0, limit: limit).filter { Self.isComplete(name: $0.name, words) }
                let have = Set(named.map(\.id))
                named += found.filter { !have.contains($0.id) }.map { refocus($0, q.focus) }
                return Array(named.prefix(limit))
            }
        }

        // house numbers: the packed address points (v1.4), else or also the street itself. When an address point answers the query,
        // the plain text search is not worth its typo and split readings (they cost more than the answer).
        var number: String?
        if !wide, plain.count >= 2, let n = Self.houseNumber(plain[0]) { number = n }
        var out: [SearchResult]
        if let n = number {
            let found = try addressHits(n, words, q)
            let answered = found.exact.contains { ($0.distanceM ?? 0) < Self.farDoorM }
            out = try textResults(q0, limit: limit, expand: !answered)
            out = try withAddresses(n, words, q, found, out, limit: limit)
        } else {
            out = try textResults(q0, limit: limit)
        }

        // the whole query is a town's name: the town first, whatever nearer street or shop has the same word
        if readings, number == nil, plain.count <= 4, q.kinds.map({ $0.isEmpty || $0.contains(.place) }) ?? true, q.bbox == nil, !wide,
           let town = try townResult(plain, q0) {
            out = Array(([town] + out.filter { $0.id != town.id }).prefix(limit))
        }

        guard readings else { return out }
        if out.isEmpty || (number == nil && !out.contains { Self.isComplete(name: $0.name, words) }) {
            out = try withTown(q0, words, q.focus, out, limit: limit)
        }
        if out.isEmpty, plain.count >= 2, let code = Self.stateCodes[region] {
            // "cary nc" with no comma, and nothing else matched
            let name = region.split(separator: "-").map(String.init)
            var w = words.words
            var zip: [String] = []
            if let l = w.last, l.count == 5, l.allSatisfy(\.isNumber) { zip = [w.removeLast()] }
            if w.count > 1, w.last == code { w.removeLast() } else if w.count > name.count, Array(w.suffix(name.count)) == name { w.removeLast(name.count) } else { w = [] }
            if !w.isEmpty {
                var s = q0; s.text = (w + zip).joined(separator: " ") + " "
                out = try textResults(s, limit: limit)
                if let town = try townResult(w.map(Self.strip), s) { out = Array(([town] + out.filter { $0.id != town.id }).prefix(limit)) }
            }
        }
        if out.isEmpty {
            for t in try looseTypos(words) {
                var s = q0; s.text = t.words.joined(separator: " ") + (t.prefixLast ? "" : " ")
                let have = Set(out.map(\.id))
                out += try textResults(s, limit: limit, expand: false).filter { !have.contains($0.id) }
            }
            out.sort { ($1.score, $0.name.count, $0.id) < ($0.score, $1.name.count, $1.id) }
            out = Array(out.prefix(limit))
        }
        return out
    }

    static let streetWords: Set<String> = Set(abbreviations.keys).union(abbreviations.values.flatMap { $0 }).union(["way", "n", "s", "e", "w"])

    /// Cheap test before looking for a town at the end of the words: some words at the start name a stop category.
    static func startsWithCategory(_ words: [String]) -> Bool {
        (1...min(3, words.count - 1)).contains { StopCategories.resolve(words.prefix($0).joined(separator: " ")) != nil }
    }

    private func townResult(_ tokens: [String], _ q: SearchQuery) throws -> SearchResult? {
        guard !tokens.isEmpty, tokens.joined().count >= 4, let c = townCentre(tokens, focus: q.focus) else { return nil }
        var s = q
        s.kinds = [.place]; s.bbox = [c.lon - 0.001, c.lat - 0.001, c.lon + 0.001, c.lat + 0.001]
        guard var r = try textResults(s, limit: 10, expand: false).first(where: { Self.tokens($0.name) == tokens }) else { return nil }
        r.score = 1
        return r
    }

    private func refocus(_ r: SearchResult, _ focus: Coordinate?) -> SearchResult {
        var r = r
        r.distanceM = focus.map { Self.haversine($0, r.location) }
        return r
    }

    /// The words before a town name, searched around that town: the index's own context line may name another town or none.
    private func withTown(_ q: SearchQuery, _ words: QueryWords, _ focus: Coordinate?, _ out: [SearchResult], limit: Int) throws -> [SearchResult] {
        guard words.words.count >= 2, let split = townSplit(words.words, focus: focus) else { return out }
        var s = q
        s.text = split.rest.joined(separator: " ") + " "
        s.focus = split.town
        let found = try textResults(s, limit: limit).filter { Self.haversine(split.town, $0.location) <= 30_000 }
        let have = Set(out.map(\.id))
        let extra = found.filter { !have.contains($0.id) }.map { refocus($0, focus) }
        // names that are exactly the words before the town go first
        let restWords = QueryWords(words: split.rest, prefixLast: false)
        let exact = extra.filter { Self.isComplete(name: $0.name, restWords) }
        let rest = extra.filter { !Self.isComplete(name: $0.name, restWords) }
        return Array((exact + out + rest).prefix(limit))
    }

    static func houseNumber(_ word: String) -> String? {
        let digits = word.prefix { $0.isASCII && $0.isNumber }
        guard (1...6).contains(digits.count), word.count - digits.count <= 1, word.dropFirst(digits.count).allSatisfy(\.isLetter) else { return nil }
        let rest = word.dropFirst(digits.count)
        if ["s", "n", "e", "w"].contains(rest) { return nil }
        return String(digits)
    }

    /// Typos `variants` does not reach: a wrong first or second letter, or a misspelling that happens to be a word of the index.
    /// Only tried when nothing matched at all.
    func looseTypos(_ q: QueryWords) throws -> [QueryWords] {
        let ws = q.words.map(Self.strip)
        guard ws.count <= 8 else { return [] }
        let counts = termCounts(Set(ws))
        // the words most likely to be the wrong one: unknown first, then rare, long before short
        let order = ws.indices.filter { ws[$0].count >= 4 && ws[$0].count <= 24 && ws[$0].allSatisfy(\.isLetter) }
            .sorted { (counts[ws[$0]] ?? 0, -ws[$0].count) < (counts[ws[$1]] ?? 0, -ws[$1].count) }
        var out: [QueryWords] = []
        for i in order.prefix(2) {
            let w = ws[i], c = Array(w)
            let typing = q.prefixLast && i == ws.count - 1
            var starts = Set([String(c.prefix(2)), String([c[1], c[0]]), String([c[0], c[2]])])
            var fixes: [(String, Int, Int)] = []
            func scan(_ prefix: String) {
                for (t, n) in terms(startingWith: prefix, lengths: (w.count - 1)...(typing ? 40 : w.count + 1)) where t != w {
                    var d = Self.editDistance(w, t)
                    if typing { for k in [w.count - 1, w.count, w.count + 1] where k > 0 && k <= t.count { d = min(d, Self.editDistance(w, String(t.prefix(k)))) } }
                    if d <= 1 { fixes.append((t, d, n)) }
                }
            }
            for s in starts { scan(s) }
            if fixes.isEmpty {   // wrong second letter: every term with the same first letter
                starts = [String(c.prefix(1))]
                scan(String(c.prefix(1)))
            }
            fixes.sort { ($0.1, -$0.2, $0.0) < ($1.1, -$1.2, $1.0) }
            var seen = Set<String>()
            for f in fixes where seen.insert(f.0).inserted && seen.count <= 4 {
                var v = q.words; v[i] = f.0
                out.append(QueryWords(words: v, prefixLast: q.prefixLast))
            }
        }
        return out
    }

    // MARK: house numbers

    private struct AddressStreet { var id: Int, name: String, context: String, lat0: Int, lon0: Int, points: [UInt8] }

    /// House-number matches from the address points: the doors with that number, and streets of that name without it.
    struct AddressHits { var exact: [SearchResult] = [], nearest: [SearchResult] = [], rest: [String] = [] }

    /// Metres: a door with the right number this far away does not beat the street of that name near the user.
    static let farDoorM = 60_000.0
    static let directions: Set<String> = ["n", "s", "e", "w", "ne", "nw", "se", "sw", "north", "south", "east", "west",
                                          "northeast", "northwest", "southeast", "southwest"]

    private func addressHits(_ number: String, _ words: QueryWords, _ q: SearchQuery) throws -> AddressHits {
        let kinds = q.kinds ?? []
        var out = AddressHits()
        guard let n = Int(number), kinds.isEmpty || kinds.contains(.address) || kinds.contains(.street) else { return out }
        var rest = Array(words.words.dropFirst())
        // "7 e..." is more likely the start of a name than of an address
        guard rest.count >= 2 || Self.strip(rest.first ?? "").count >= 3 else { return out }
        if let code = Self.stateCodes[region], rest.count > 1 {
            let name = region.split(separator: "-").map(String.init)
            var zip: [String] = []
            if let l = rest.last, l.count == 5, l.allSatisfy(\.isNumber), rest.count > 1 { zip = [rest.removeLast()] }
            if rest.count > 1, rest.last == code { rest.removeLast() } else if rest.count > name.count, Array(rest.suffix(name.count)) == name { rest.removeLast(name.count) }
            rest += zip
        }
        out.rest = rest
        var exact: [SearchResult] = [], nearest: [(SearchResult, Int)] = []
        if hasAddressPoints {
            let prefixLast = words.prefixLast
            var streets = try addressStreets(QueryWords(words: rest, prefixLast: prefixLast), q)
            if streets.isEmpty {
                for v in addressTypos(QueryWords(words: rest, prefixLast: prefixLast)) {
                    streets = try addressStreets(v, q)
                    if !streets.isEmpty { break }
                }
            }
            if streets.isEmpty, rest.count >= 3 {
                // trailing words that are a town the address list files under another name, or a wrong ZIP
                for k in 1...min(3, rest.count - 2) {
                    streets = try addressStreets(QueryWords(words: Array(rest.dropLast(k)), prefixLast: false), q)
                    if !streets.isEmpty { break }
                }
            }
            // "932 s cross st" where the list has plain "Cross Street" near the user, and South Cross Street only far away
            let bare = rest.filter { !Self.directions.contains($0) }
            if bare.count < rest.count, !bare.isEmpty, !streets.contains(where: { Self.point(in: $0.points, number: n)?.number == n }) {
                let have = Set(streets.map(\.id))
                streets += try addressStreets(QueryWords(words: bare, prefixLast: prefixLast && bare.last == rest.last), q).filter { !have.contains($0.id) }
            }
            for s in streets {
                guard let p = Self.point(in: s.points, number: n) else { continue }
                let loc = Coordinate(lat: Double(s.lat0 + p.lat) / 1e5, lon: Double(s.lon0 + p.lon) / 1e5)
                if let b = q.bbox, !(b[0]...b[2]).contains(loc.lon) || !(b[1]...b[3]).contains(loc.lat) { continue }
                let d = q.focus.map { Self.haversine($0, loc) }
                let isExact = p.number == n
                var r = SearchResult(id: (1 << 50) | (s.id << 24) | (isExact ? n & 0xFFFFFF : 0), kind: isExact ? .address : .street,
                                     name: isExact ? "\(number) \(s.name)" : s.name, context: s.context, location: loc, distanceM: d,
                                     score: 0, osm: "a\(s.id)" + (isExact ? "/\(number)" : ""))
                r.rank = 10
                r.score = 0.5 + 0.3 * (d.map { 1 / (1 + $0 / 10_000) } ?? 0.5) + (isExact ? 0.02 : 0)
                if isExact { if kinds.isEmpty || kinds.contains(.address) { exact.append(r) } }
                else if kinds.isEmpty || kinds.contains(.street) { nearest.append((r, abs(p.number - n))) }
            }
            // the street whose name is the words typed first ("Main Street" before "Main Street Extension"), then the nearest
            let typed = QueryWords(words: rest, prefixLast: prefixLast)
            func named(_ r: SearchResult) -> Int {
                let street = r.kind == .address ? String(r.name.drop { $0 != " " }) : r.name
                return Self.isComplete(name: street, typed) ? 0 : 1
            }
            exact.sort { (named($0), $0.distanceM ?? 0, $0.id) < (named($1), $1.distanceM ?? 0, $1.id) }
            nearest.sort { (named($0.0), $0.0.distanceM ?? 0, $0.1, $0.0.id) < (named($1.0), $1.0.distanceM ?? 0, $1.1, $1.0.id) }
        }
        out.exact = exact; out.nearest = nearest.map(\.0)
        return out
    }

    /// The results for a query that starts with a house number: doors with that number first, else the street.
    private func withAddresses(_ number: String, _ words: QueryWords, _ q: SearchQuery, _ found: AddressHits, _ text: [SearchResult], limit: Int) throws -> [SearchResult] {
        let kinds = q.kinds ?? [], rest = found.rest, exact = found.exact
        guard !rest.isEmpty else { return text }
        // an index row with the number is this address only if the street is too ("115 S Columbia St" is not 115 South Elm Street, Columbia)
        let key = rest.map(Self.strip).first { !Self.directions.contains($0) } ?? Self.strip(rest[0])
        func exactInText(_ r: SearchResult) -> Bool {
            let t = Self.tokens(r.name)
            return r.kind == .address && Self.houseNumber(t.first ?? "") == number && (t.dropFirst().first { !Self.directions.contains($0) }.map { $0.hasPrefix(key) || Self.editDistance($0, key) <= 1 } ?? false)
        }
        // OSM's own address rows with that number; one row per door when both sources have it
        let osm = text.filter(exactInText)
        var doors = osm + exact.filter { e in !osm.contains { Self.haversine($0.location, e.location) < 250 } }
        if q.focus != nil, !osm.isEmpty, !exact.isEmpty { doors.sort { ($0.distanceM ?? 0, $0.id) < ($1.distanceM ?? 0, $1.id) } }
        var other = text.filter { !exactInText($0) }
        if let first = found.nearest.first, let d = first.distanceM, d < 30_000, !doors.isEmpty, doors.allSatisfy({ ($0.distanceM ?? 0) > Self.farDoorM }) {
            // no door with this number anywhere near, but the street is: the street, then the far doors
            return Array((found.nearest.prefix(2) + doors + other).prefix(limit))
        }
        if !doors.isEmpty {
            // a place whose whole name is what was typed ("54 Grill") stays first
            let names = other.filter { $0.kind == .poi && Self.isComplete(name: $0.name, words) }
            let ids = Set(names.map(\.id))
            return Array((names + doors + other.filter { !ids.contains($0.id) }).prefix(limit))
        }
        var streets = Array(found.nearest.prefix(3))
        if !streets.isEmpty { other.removeAll { $0.kind == .address } }   // other houses with this number, on other streets
        if streets.isEmpty, text.isEmpty, kinds.isEmpty || kinds.contains(.street) {
            // no address points (or none for this street): the street row of the index, without the number
            var s = q
            s.text = rest.joined(separator: " ") + (words.prefixLast ? "" : " ")
            s.kinds = [.street]
            streets = try textResults(s, limit: 3)
        }
        let names = other.filter { $0.kind == .poi }
        let ids = Set(names.map(\.id))
        return Array((names.prefix(2) + streets + names.dropFirst(2) + other.filter { !ids.contains($0.id) }).prefix(limit))
    }

    private func addressStreets(_ w: QueryWords, _ q: SearchQuery) throws -> [AddressStreet] {
        guard let m = Self.matchExpression(w) else { return [] }
        var sql = """
            SELECT s.id, s.name, s.context, s.lat_e5, s.lon_e5, s.points FROM addr_fts CROSS JOIN addr_street s ON s.id = addr_fts.rowid
            WHERE addr_fts MATCH ?1
            """
        if let f = q.focus {
            let c = cos(f.lat * .pi / 180)
            sql += " ORDER BY (s.lat_e5 - \(Int(f.lat * 1e5))) * (s.lat_e5 - \(Int(f.lat * 1e5))) + (s.lon_e5 - \(Int(f.lon * 1e5))) * (s.lon_e5 - \(Int(f.lon * 1e5))) * \(c * c)"
        }
        sql += " LIMIT 400"
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw SearchError.invalidQuery(String(cString: sqlite3_errmsg(db))) }
        sqlite3_bind_text(st, 1, m, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        var out: [AddressStreet] = []
        var rc = sqlite3_step(st)
        while rc == SQLITE_ROW {
            let len = Int(sqlite3_column_bytes(st, 5))
            let bytes = sqlite3_column_blob(st, 5).map { Array(UnsafeRawBufferPointer(start: $0, count: len)) } ?? []
            out.append(AddressStreet(id: Int(sqlite3_column_int64(st, 0)), name: Self.text(st, 1), context: Self.text(st, 2),
                                     lat0: Int(sqlite3_column_int64(st, 3)), lon0: Int(sqlite3_column_int64(st, 4)), points: bytes))
            rc = sqlite3_step(st)
        }
        guard rc == SQLITE_DONE else { throw SearchError.invalidQuery(String(cString: sqlite3_errmsg(db))) }
        return out
    }

    /// Readings with one street word corrected from the address table's own words, when that word is in no street name.
    private func addressTypos(_ q: QueryWords) -> [QueryWords] {
        guard sqlite3_exec(db, "CREATE VIRTUAL TABLE IF NOT EXISTS temp.lb_addr_vocab USING fts5vocab(main, addr_fts, row)", nil, nil, nil) == SQLITE_OK else { return [] }
        let ws = q.words.map(Self.strip)
        var out: [QueryWords] = []
        for (i, w) in ws.enumerated() where w.count >= 4 && w.count <= 24 && w.allSatisfy(\.isLetter) {
            let typing = q.prefixLast && i == ws.count - 1
            let c = Array(w)
            var known = false
            var fixes: [(String, Int, Int)] = []
            var seen = Set<String>()
            for start in [String(c.prefix(2)), String([c[1], c[0]]), String([c[0], c[2]]), String(c.prefix(1))] {
                if start.count == 1 && !fixes.isEmpty { break }
                var st: OpaquePointer?
                defer { sqlite3_finalize(st) }
                let sql = "SELECT term, doc FROM temp.lb_addr_vocab WHERE term >= ?1 AND term < ?2 AND length(term) >= ?3"
                guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return out }
                let next = String(start.dropLast()) + String(UnicodeScalar(start.unicodeScalars.last!.value + 1)!)
                sqlite3_bind_text(st, 1, start, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                sqlite3_bind_text(st, 2, next, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                sqlite3_bind_int(st, 3, Int32(w.count - 1))
                while sqlite3_step(st) == SQLITE_ROW {
                    let t = Self.text(st, 0)
                    if t == w || (typing && t.hasPrefix(w)) { known = true; break }
                    guard t.count <= (typing ? 40 : w.count + 1), seen.insert(t).inserted else { continue }
                    var d = Self.editDistance(w, t)
                    if typing { for k in [w.count - 1, w.count, w.count + 1] where k > 0 && k <= t.count { d = min(d, Self.editDistance(w, String(t.prefix(k)))) } }
                    if d <= 1 { fixes.append((t, d, Int(sqlite3_column_int64(st, 1)))) }
                }
                if known { break }
            }
            if known { continue }
            fixes.sort { ($0.1, -$0.2, $0.0) < ($1.1, -$1.2, $1.0) }
            for f in fixes.prefix(3) {
                var v = q.words; v[i] = f.0
                out.append(QueryWords(words: v, prefixLast: q.prefixLast))
            }
        }
        return out
    }

    /// The point of house number `number` in a packed street (search.md v1.4: varint triples of number delta, latitude and
    /// longitude offset, sorted by number), or the point with the closest number, same side of the street preferred.
    static func point(in blob: [UInt8], number: Int) -> (number: Int, lat: Int, lon: Int)? {
        var i = 0
        func next() -> Int? {
            var v = 0, s = 0
            while i < blob.count, s < 56 {
                let b = blob[i]; i += 1
                v |= Int(b & 0x7F) << s
                if b & 0x80 == 0 { return v }
                s += 7
            }
            return nil
        }
        var cur = 0, best: (number: Int, lat: Int, lon: Int)?, bestCost = Int.max
        while let d = next(), let la = next(), let lo = next() {
            cur += d
            if cur == number { return (cur, la, lo) }
            let cost = abs(cur - number) * 2 + ((cur ^ number) & 1)
            if cost < bestCost { bestCost = cost; best = (cur, la, lo) }
        }
        return best
    }
}
