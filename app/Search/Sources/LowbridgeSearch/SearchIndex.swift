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
    }
    deinit { sqlite3_close(db) }

    public func search(_ q: SearchQuery) throws -> SearchResponse {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let limit = q.limit ?? 10
        guard (1...50).contains(limit) else { throw SearchError.invalidQuery("limit must be 1...50") }
        if let f = q.focus, !(-90...90).contains(f.lat) || !(-180...180).contains(f.lon) {
            throw SearchError.invalidQuery("focus out of range")
        }
        if let b = q.bbox, !(b.count == 4 && b[0] <= b[2] && b[1] <= b[3] && b[0] >= -180 && b[2] <= 180
                             && b[1] >= -90 && b[3] <= 90) {
            throw SearchError.invalidQuery("bbox must be [min_lon, min_lat, max_lon, max_lat]")
        }
        let info = SearchResponse.IndexInfo(region: region, osmTimestamp: osmTimestamp)
        func response(_ r: [SearchResult]) -> SearchResponse {
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            return SearchResponse(results: r, meta: .init(computeMs: ms, index: info))
        }
        guard let match = Self.matchExpression(q.text) else { return response([]) }

        var sql = """
            SELECT p.id, p.kind, p.name, p.context, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id, bm25(place_fts, 10.0, 1.0)
            FROM place_fts JOIN place p ON p.id = place_fts.rowid WHERE place_fts MATCH ?1
            """
        if let ks = q.kinds, !ks.isEmpty {
            sql += " AND p.kind IN (\(ks.map { String(Self.kindList.firstIndex(of: $0)!) }.joined(separator: ",")))"
        }
        if q.bbox != nil { sql += " AND p.lon_e7 BETWEEN ?2 AND ?4 AND p.lat_e7 BETWEEN ?3 AND ?5" }
        sql += " ORDER BY bm25(place_fts, 10.0, 1.0) LIMIT \(Self.candidateLimit)"

        func fetch(_ match: String) throws -> [(r: SearchResult, bm: Double, rank: Int)] {
            var st: OpaquePointer?
            defer { sqlite3_finalize(st) }
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
                throw SearchError.invalidQuery(String(cString: sqlite3_errmsg(db)))
            }
            sqlite3_bind_text(st, 1, match, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            if let b = q.bbox {
                for (i, v) in b.enumerated() { sqlite3_bind_int64(st, Int32(2 + i), Int64((v * 1e7).rounded())) }
            }
            var rows: [(r: SearchResult, bm: Double, rank: Int)] = []
            while sqlite3_step(st) == SQLITE_ROW {
                let loc = Coordinate(lat: Double(sqlite3_column_int64(st, 4)) / 1e7, lon: Double(sqlite3_column_int64(st, 5)) / 1e7)
                let kind = Self.kindList[Int(sqlite3_column_int(st, 1))]
                let r = SearchResult(id: Int(sqlite3_column_int64(st, 0)), kind: kind, name: Self.text(st, 2), context: Self.text(st, 3),
                                     location: loc, distanceM: q.focus.map { Self.haversine($0, loc) }, score: 0,
                                     osm: Self.text(st, 7) + String(sqlite3_column_int64(st, 8)))
                rows.append((r, sqlite3_column_double(st, 9), Int(sqlite3_column_int(st, 6))))
            }
            return rows
        }
        // Speed: bm25-sorting every match of a broad query ("durham" matches ~130k NC rows via context) takes
        // hundreds of ms. Try name-only matches first; only if they do not fill the candidate set, run the
        // full name+context query (a superset of the name-only matches).
        var cands = try fetch("name : (\(match))")
        if cands.count < Self.candidateLimit { cands = try fetch(match) }
        // bm25 is lower-is-better (negative); map to 0..1 within the candidate set.
        let lo = cands.map(\.bm).min() ?? 0, hi = cands.map(\.bm).max() ?? 0
        var out = cands.map { c -> SearchResult in
            var r = c.r
            let text = hi > lo ? (hi - c.bm) / (hi - lo) : 1
            let near = r.distanceM.map { 1 / (1 + $0 / 1000 / 10) } ?? 0.5
            r.score = 0.5 * text + 0.3 * near + 0.2 * Double(c.rank) / 100
            return r
        }
        out.sort { ($1.score, $0.name.count, $0.id) < ($0.score, $1.name.count, $1.id) }
        return response(Array(out.prefix(limit)))
    }

    // MARK: query parsing

    static let abbreviations: [String: [String]] = [
        "st": ["street"], "rd": ["road"], "ave": ["avenue"], "av": ["avenue"], "blvd": ["boulevard"], "dr": ["drive"],
        "hwy": ["highway"], "ln": ["lane"], "ct": ["court"], "pl": ["place"], "pkwy": ["parkway"], "cir": ["circle"],
        "trl": ["trail"], "ter": ["terrace"], "n": ["north"], "s": ["south"], "e": ["east"], "w": ["west"],
        "ne": ["northeast"], "nw": ["northwest"], "se": ["southeast"], "sw": ["southwest"],
    ]

    /// FTS5 MATCH expression, or nil for empty text. Every token ANDed; last token is a prefix unless the text ends with a space.
    static func matchExpression(_ text: String) -> String? {
        let folded = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let tokens = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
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
