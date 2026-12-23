import Foundation
import SQLite3

/// One open `*.search.sqlite` file (a region's whole index, or one shard of the US set) behind a `SearchIndex`. Opening reads only the
/// `meta` table and the list of tables. One thread at a time may use a part; `SearchIndex` gives each of its parts its own thread.
public final class SearchPart: @unchecked Sendable {
    public let path: String, region: String, osmTimestamp: String
    /// Every state with rows in the file (region ids, "north-carolina"), the one with the most rows first.
    public let states: [String]
    /// The credit line of an address layer's source, shown with its addresses; nil for a region or a search shard.
    public let credit: String?
    let db: OpaquePointer?
    let hasPoiTags: Bool, hasBrandIndex: Bool, hasTourism: Bool, hasSource: Bool, hasOvertureTable: Bool, hasAddressPoints: Bool

    public init(path: String) throws {
        var h: OpaquePointer?
        guard FileManager.default.fileExists(atPath: path),
              sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(h)
            throw SearchError.indexMissing("no index file at \(path)")
        }
        var meta: [String: String] = [:]
        var st: OpaquePointer?
        let rc = sqlite3_prepare_v2(h, "SELECT key, value FROM meta", -1, &st, nil)
        while rc == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW { meta[SearchIndex.text(st, 0)] = SearchIndex.text(st, 1) }
        sqlite3_finalize(st)
        guard rc == SQLITE_OK else { sqlite3_close(h); throw SearchError.indexVersion("not a lowbridge search index") }
        guard meta["format"] == "lowbridge-search", meta["version"] == "1" else {
            sqlite3_close(h)
            throw SearchError.indexVersion("unsupported index \(meta["format"] ?? "?") v\(meta["version"] ?? "?")")
        }
        db = h; self.path = path
        region = meta["region"] ?? ""; osmTimestamp = meta["osm_timestamp"] ?? ""
        states = meta["states"].map { $0.split(separator: ",").map(String.init) } ?? [region]
        credit = meta["address_source"] == nil ? nil : meta["attribution"]
        let tables = Set(Self.strings(h, "SELECT name FROM sqlite_master WHERE type IN ('table')"))
        hasPoiTags = tables.contains("poi_tag"); hasBrandIndex = tables.contains("brand_fts")
        hasTourism = hasPoiTags && Self.strings(h, "SELECT name FROM pragma_table_info('poi_tag')").contains("tourism")
        hasSource = Self.strings(h, "SELECT name FROM pragma_table_info('place')").contains("source")
        hasOvertureTable = tables.contains("overture_place")
        hasAddressPoints = tables.contains("addr_street") && tables.contains("addr_fts")
    }
    deinit { sqlite3_close(db) }

    private var vocabTables: [String: Bool] = [:]

    /// `temp.<name>`: the terms of a full-text table with their document counts (fts5vocab; works on the read-only handle).
    func vocab(_ name: String, of fts: String) -> Bool {
        if let v = vocabTables[name] { return v }
        let ok = sqlite3_exec(db, "CREATE VIRTUAL TABLE IF NOT EXISTS temp.\(name) USING fts5vocab(main, \(fts), row)", nil, nil, nil) == SQLITE_OK
        vocabTables[name] = ok
        return ok
    }

    /// Runs `sql` and reads every row. A failing prepare or step throws, so a bad query never looks like "no matches".
    func rows<T>(_ sql: String, bind: (OpaquePointer?) -> Void = { _ in }, _ read: (OpaquePointer?) -> T?) throws -> [T] {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw SearchError.invalidQuery(String(cString: sqlite3_errmsg(db))) }
        bind(st)
        var out: [T] = []
        var rc = sqlite3_step(st)
        while rc == SQLITE_ROW { if let v = read(st) { out.append(v) }; rc = sqlite3_step(st) }
        guard rc == SQLITE_DONE else { throw SearchError.invalidQuery(String(cString: sqlite3_errmsg(db))) }
        return out
    }

    static func strings(_ db: OpaquePointer?, _ sql: String) -> [String] {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return [] }
        var out: [String] = []
        while sqlite3_step(st) == SQLITE_ROW { out.append(SearchIndex.text(st, 0)) }
        return out
    }
}

/// Binds text by copy (the Swift string does not outlive the call).
func bindText(_ st: OpaquePointer?, _ i: Int32, _ s: String) {
    sqlite3_bind_text(st, i, s, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
}
