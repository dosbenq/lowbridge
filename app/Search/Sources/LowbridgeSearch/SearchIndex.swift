import Foundation
import SQLite3

/// Read-only handle on one region's `*.search.sqlite`. Not thread-safe: use from one queue at a time.
public final class SearchIndex {
    public let region: String, osmTimestamp: String
    private var db: OpaquePointer?
    private static let candidateLimit = 200
    private static let kindList = Kind.allCases   // index = place.kind

    public init(path: String) throws {
        guard FileManager.default.fileExists(atPath: path),
              sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw SearchError.indexMissing("no index file at \(path)")
        }
        var meta: [String: String] = [:]
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM meta", -1, &st, nil) == SQLITE_OK else {
            sqlite3_close(db); throw SearchError.indexVersion("not a lowbridge search index")
        }
        while sqlite3_step(st) == SQLITE_ROW { meta[Self.text(st, 0)] = Self.text(st, 1) }
        guard meta["format"] == "lowbridge-search", meta["version"] == "1" else {
            sqlite3_close(db)
            throw SearchError.indexVersion("unsupported index \(meta["format"] ?? "?") v\(meta["version"] ?? "?")")
        }
        region = meta["region"] ?? ""; osmTimestamp = meta["osm_timestamp"] ?? ""
        let tables = Set(Self.strings(db, "SELECT name FROM sqlite_master WHERE type IN ('table')"))
        hasPoiTags = tables.contains("poi_tag"); hasBrandIndex = tables.contains("brand_fts")
        hasTourism = hasPoiTags && Self.strings(db, "SELECT name FROM pragma_table_info('poi_tag')").contains("tourism")
    }
    deinit { sqlite3_close(db) }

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
            out += try textResults(q, limit: limit).filter { !have.contains($0.id) }.prefix(limit - out.count)
        }
        return response(try attachTags(out))
    }

    /// True when the file has the v1.1 `poi_tag` table (categories, brands, `SearchResult.poi`). Older files still search by text.
    public private(set) var hasPoiTags = false
    /// True when `poi_tag` has the v1.2 `tourism` column (hotel, motel). Older v1.1 files lack it, so "hotel" falls back to text.
    public private(set) var hasTourism = false
    private var hasBrandIndex = false

    // MARK: text search (name, context, brand)

    private typealias Cand = (r: SearchResult, bm: Double?, rank: Int)   // bm nil: matched only through the brand field

    private func textResults(_ q: SearchQuery, limit: Int) throws -> [SearchResult] {
        guard let match = Self.matchExpression(q.text) else { return [] }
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
            var st: OpaquePointer?
            defer { sqlite3_finalize(st) }
            let full = sql + (near ? nearOrder : brand ? brandOrder : bm25Order)
            guard sqlite3_prepare_v2(db, full, -1, &st, nil) == SQLITE_OK else {
                throw SearchError.invalidQuery(String(cString: sqlite3_errmsg(db)))
            }
            sqlite3_bind_text(st, 1, match, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            if let b = q.bbox {
                for (i, v) in b.enumerated() { sqlite3_bind_int64(st, Int32(2 + i), Int64((v * 1e7).rounded())) }
            }
            if near, let f = q.focus {
                sqlite3_bind_double(st, 6, f.lat * 1e7); sqlite3_bind_double(st, 7, f.lon * 1e7); sqlite3_bind_double(st, 8, cosLat * cosLat)
            }
            var rows: [Cand] = []
            while sqlite3_step(st) == SQLITE_ROW {
                rows.append((self.result(st, focus: q.focus), brand ? nil : sqlite3_column_double(st, 9), Int(sqlite3_column_int(st, 6))))
            }
            return rows
        }
        // Speed: bm25-sorting every match of a broad query ("durham" matches ~130k NC rows via context) takes
        // hundreds of ms. Try name-only matches first; only if they do not fill the candidate set, run the
        // full name+context query (a superset of the name-only matches).
        var cands = try fetch(sql, "name : (\(match))", near: false)
        if cands.count >= Self.candidateLimit, q.focus != nil {
            // The bm25 cut is arbitrary among equal matches: add the nearest ones too.
            let have = Set(cands.map(\.r.id))
            cands += try fetch(sql, "name : (\(match))", near: true).filter { !have.contains($0.r.id) }
        }
        if cands.count < Self.candidateLimit { cands = try fetch(sql, match, near: false) }
        if hasBrandIndex {
            let have = Set(cands.map(\.r.id))
            cands += try fetch(brandSQL, match, near: q.focus != nil, brand: true).filter { !have.contains($0.r.id) }
        }
        // bm25 is lower-is-better (negative); map to 0..1 within the candidate set. Brand-only matches count as full text matches.
        let bms = cands.compactMap(\.bm)
        let lo = bms.min() ?? 0, hi = bms.max() ?? 0
        // bm25 also counts the length of the context column, so rows with the very same name differ slightly and the
        // 0..1 mapping would turn that noise into a large text difference; an exact name match is a full text match.
        let qTokens = Self.tokens(q.text)
        var res = cands.map { c -> SearchResult in
            var r = c.r
            let exact = Self.tokens(r.name) == qTokens
            let text = exact ? 1 : c.bm.map { hi > lo ? (hi - $0) / (hi - lo) : 1 } ?? 1
            r.score = Self.score(text: text, near: r.distanceM, rank: c.rank)
            return r
        }
        res.sort { ($1.score, $0.name.count, $0.id) < ($0.score, $1.name.count, $1.id) }
        return Array(res.prefix(limit))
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
    private func categoryResults(_ cat: StopCategory, _ q: SearchQuery, _ limit: Int) throws -> [SearchResult] {
        func quoted(_ v: [String]) -> String { v.map { "'" + $0 + "'" }.joined(separator: ",") }   // values come from the static table
        var terms: [String] = []
        if !cat.amenities.isEmpty { terms.append("t.amenity IN (\(quoted(cat.amenities)))") }
        if !cat.shops.isEmpty { terms.append("t.shop IN (\(quoted(cat.shops)))") }
        if !cat.tourisms.isEmpty && hasTourism { terms.append("t.tourism IN (\(quoted(cat.tourisms)))") }
        if !cat.cuisines.isEmpty {
            let any = cat.cuisines.map { "instr(';' || replace(t.cuisine, ' ', '') || ';', ';\($0);') > 0" }.joined(separator: " OR ")
            terms.append("(t.amenity IN (\(quoted(StopCategories.cuisineAmenities))) AND (\(any)))")
        }
        guard !terms.isEmpty else { return [] }
        let sql = """
            SELECT p.id, p.kind, p.name, p.context, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id
            FROM poi_tag t JOIN place p ON p.id = t.id
            WHERE (\(terms.joined(separator: " OR "))) AND p.lon_e7 BETWEEN ?1 AND ?3 AND p.lat_e7 BETWEEN ?2 AND ?4
            """
        func fetch(_ box: [Double]) throws -> [SearchResult] {
            var st: OpaquePointer?
            defer { sqlite3_finalize(st) }
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
                throw SearchError.invalidQuery(String(cString: sqlite3_errmsg(db)))
            }
            for (i, v) in box.enumerated() { sqlite3_bind_int64(st, Int32(1 + i), Int64((v * 1e7).rounded())) }
            var rows: [SearchResult] = []
            while sqlite3_step(st) == SQLITE_ROW { rows.append(result(st, focus: q.focus)) }
            return rows
        }
        let user = q.bbox ?? [-180, -90, 180, 90]
        func order(_ rs: [SearchResult]) -> [SearchResult] {
            var rs = rs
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

    // MARK: POI tags

    private func attachTags(_ results: [SearchResult]) throws -> [SearchResult] {
        guard hasPoiTags else { return results }
        let ids = results.filter { $0.kind == .poi }.map(\.id)
        guard !ids.isEmpty else { return results }
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        let sql = "SELECT id, amenity, shop, cuisine, brand, brand_wikidata, \(hasTourism ? "tourism" : "''") FROM poi_tag WHERE id IN (\(ids.map(String.init).joined(separator: ",")))"
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return results }
        var tags: [Int: PoiTags] = [:]
        func opt(_ i: Int32) -> String? { let s = Self.text(st, i); return s.isEmpty ? nil : s }
        while sqlite3_step(st) == SQLITE_ROW {
            tags[Int(sqlite3_column_int64(st, 0))] = PoiTags(amenity: opt(1), shop: opt(2), cuisine: opt(3), brand: opt(4), brandWikidata: opt(5), tourism: opt(6))
        }
        return results.map { var r = $0; r.poi = tags[r.id]; return r }
    }

    // MARK: query parsing

    static let abbreviations: [String: [String]] = [
        "st": ["street"], "rd": ["road"], "ave": ["avenue"], "av": ["avenue"], "blvd": ["boulevard"], "dr": ["drive"],
        "hwy": ["highway"], "ln": ["lane"], "ct": ["court"], "pl": ["place"], "pkwy": ["parkway"], "cir": ["circle"],
        "trl": ["trail"], "ter": ["terrace"], "n": ["north"], "s": ["south"], "e": ["east"], "w": ["west"],
        "ne": ["northeast"], "nw": ["northwest"], "se": ["southeast"], "sw": ["southwest"],
    ]

    /// FTS5 MATCH expression, or nil for empty text. Every token ANDed; last token is a prefix unless the text ends with a space.
    static func tokens(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func matchExpression(_ text: String) -> String? {
        let folded = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let tokens = Self.tokens(text)
        guard !tokens.isEmpty else { return nil }
        let prefixLast = !(folded.last?.isWhitespace ?? false)
        // A lone 1-character prefix ("d*") has no prefix index and matches ~everything (~500 ms): no results yet.
        if prefixLast && tokens.count == 1 && tokens[0].count == 1 { return nil }
        let groups = tokens.enumerated().map { i, t -> String in
            let star = (prefixLast && i == tokens.count - 1) ? "*" : ""
            // a prefix term already covers expansions that start with it ("st"* matches street)
            let more = (abbreviations[t] ?? []).filter { star.isEmpty || !$0.hasPrefix(t) }
            let alts = ["\"\(t)\"\(star)"] + more.map { "\"\($0)\"" }
            return alts.count == 1 ? alts[0] : "(" + alts.joined(separator: " OR ") + ")"
        }
        return groups.joined(separator: " AND ")
    }

    private static func strings(_ db: OpaquePointer?, _ sql: String) -> [String] {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        var out: [String] = []
        while sqlite3_step(st) == SQLITE_ROW { out.append(text(st, 0)) }
        return out
    }

    private static func text(_ st: OpaquePointer?, _ i: Int32) -> String {
        sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
    }

    static func haversine(_ a: Coordinate, _ b: Coordinate) -> Double {
        let r = 6_371_000.0, p = Double.pi / 180
        let dLat = (b.lat - a.lat) * p, dLon = (b.lon - a.lon) * p
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.lat * p) * cos(b.lat * p) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}
