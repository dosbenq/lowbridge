import Foundation
import SQLite3

/// The bundled US place list (states, cities, towns, ZIPs; scripts/ww/build_gazetteer.py): what makes a typed town known everywhere, with no
/// connection and before any search shard is on the phone. It also says which shards a query such as "coffee in austin" needs.
public final class Gazetteer: @unchecked Sendable {
    public enum TownKind: Int, Sendable { case state = 0, city, town, village, hamlet, suburb, zip, postal }

    public struct Town: Sendable, Equatable {
        public var id: Int, name: String
        /// Two-letter state code, "TX".
        public var state: String
        public var kind: TownKind, location: Coordinate
        /// Number of addresses in the place; stands in for population.
        public var size: Int
        /// The distance from `location` that holds 90% of its addresses.
        public var radiusKm: Double
        /// "Austin, TX", "Texas", "78701".
        public var label: String { kind == .state ? name : kind == .zip ? name : "\(name), \(state)" }
    }

    public static let bundled: Gazetteer? = Bundle.module.url(forResource: "us-places", withExtension: "sqlite").flatMap { try? Gazetteer(path: $0.path) }

    private var db: OpaquePointer?

    public init(path: String) throws {
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              SearchPart.strings(db, "SELECT value FROM meta WHERE key = 'format'") == ["lowbridge-gazetteer"] else {
            sqlite3_close(db); db = nil
            throw SearchError.indexVersion("not a lowbridge gazetteer")
        }
    }
    deinit { sqlite3_close(db) }

    private static let short = ["saint": "st", "mount": "mt", "fort": "ft"]
    static func key(_ words: [String]) -> String { words.map { short[$0] ?? $0 }.joined(separator: " ") }

    private static let columns = "SELECT n, key, name, state, kind, lat_e4, lon_e4, size, radius_km FROM town "

    private func read(_ sql: String, _ bind: (OpaquePointer?) -> Void) -> [Town] {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, Self.columns + sql, -1, &st, nil) == SQLITE_OK else { return [] }
        bind(st)
        var out: [Town] = []
        while sqlite3_step(st) == SQLITE_ROW {
            let key = SearchIndex.text(st, 1), name = SearchIndex.text(st, 2), kind = TownKind(rawValue: Int(sqlite3_column_int(st, 4))) ?? .hamlet
            out.append(Town(id: Int(sqlite3_column_int64(st, 0)), name: kind == .zip ? key : name.isEmpty ? key.capitalized : name,
                            state: SearchIndex.text(st, 3), kind: kind,
                            location: Coordinate(lat: Double(sqlite3_column_int(st, 5)) / 1e4, lon: Double(sqlite3_column_int(st, 6)) / 1e4),
                            size: Int(sqlite3_column_int(st, 7)), radiusKm: Double(sqlite3_column_int(st, 8))))
        }
        return out
    }

    /// Every place with exactly this name, the largest first. `state` is a two-letter code.
    public func named(_ name: String, state: String? = nil) -> [Town] { towns(SearchIndex.tokens(name), state: state) }

    func towns(_ words: [String], state: String? = nil) -> [Town] {
        let k = Self.key(words)
        return read("WHERE key = ?1 ORDER BY size DESC, n") { bindText($0, 1, k) }.filter { state == nil || $0.state == state }
    }

    /// The largest places whose name starts with the words, the last one still being typed.
    func starting(_ words: [String], state: String? = nil, limit: Int) -> [Town] {
        let k = Self.key(words)
        return read("WHERE key >= ?1 AND key < ?2 AND kind != 6 \(state == nil ? "" : "AND state = ?3 ")ORDER BY size DESC, n LIMIT \(limit)") {
            bindText($0, 1, k); bindText($0, 2, k + "\u{7f}")
            if let state { bindText($0, 3, state) }
        }
    }

    /// Places one typing error away from the words ("ralegih"), best first: a wrong, missing, extra or swapped letter in a name of five
    /// letters or more. The first letter is right or swapped with the second. Only places of 500 addresses or more, so names of shops rarely hit one.
    func misspelled(_ words: [String], state: String? = nil, focus: Coordinate?) -> [Town] {
        let k = Self.key(words), c = Array(k)
        guard c.count >= 5, c.allSatisfy({ $0.isLetter || $0 == " " }) else { return [] }
        let found = Set([String(c[0]), String(c[1])]).flatMap { first in
            read("WHERE key >= ?1 AND key < ?2 AND kind NOT IN (0, 6) AND size >= 500 AND length(key) BETWEEN ?3 AND ?4 \(state == nil ? "" : "AND state = ?5")") {
                bindText($0, 1, first); bindText($0, 2, first + "\u{7f}")
                sqlite3_bind_int($0, 3, Int32(c.count - 1)); sqlite3_bind_int($0, 4, Int32(c.count + 1))
                if let state { bindText($0, 5, state) }
            }
        }.filter { SearchIndex.editDistance(Self.key(SearchIndex.tokens($0.name)), k) == 1 }
        return ranked(found, focus, here: 3)
    }

    /// The nearest city, town or village, within about 60 km: which state a place is in, and a name for it.
    public func nearest(to c: Coordinate) -> Town? {
        let dLat = 0.55, dLon = 0.55 / max(cos(c.lat * .pi / 180), 0.1)
        return read("WHERE kind IN (1, 2, 3, 7) AND lat_e4 BETWEEN ?1 AND ?2 AND lon_e4 BETWEEN ?3 AND ?4") {
            sqlite3_bind_int($0, 1, Int32((c.lat - dLat) * 1e4)); sqlite3_bind_int($0, 2, Int32((c.lat + dLat) * 1e4))
            sqlite3_bind_int($0, 3, Int32((c.lon - dLon) * 1e4)); sqlite3_bind_int($0, 4, Int32((c.lon + dLon) * 1e4))
        }.min { SearchIndex.haversine(c, $0.location) < SearchIndex.haversine(c, $1.location) }
    }

    /// The state of a point, or nil when it is not clear: a town of another state is nearly as close (a state line), so naming either
    /// state in an address could be wrong (NAV-21). Also returns the nearest town.
    public func nearestWithState(to c: Coordinate) -> (town: Town, state: String?)? {
        let dLat = 0.55, dLon = 0.55 / max(cos(c.lat * .pi / 180), 0.1)
        let all: [Town] = read("WHERE kind IN (1, 2, 3, 7) AND lat_e4 BETWEEN ?1 AND ?2 AND lon_e4 BETWEEN ?3 AND ?4") {
            sqlite3_bind_int($0, 1, Int32((c.lat - dLat) * 1e4)); sqlite3_bind_int($0, 2, Int32((c.lat + dLat) * 1e4))
            sqlite3_bind_int($0, 3, Int32((c.lon - dLon) * 1e4)); sqlite3_bind_int($0, 4, Int32((c.lon + dLon) * 1e4))
        }
        let sorted: [(t: Town, d: Double)] = all.map { (t: $0, d: SearchIndex.haversine(c, $0.location)) }.sorted { $0.d < $1.d }
        guard let first = sorted.first else { return nil }
        let other: (t: Town, d: Double)? = sorted.first { $0.t.state != first.t.state }
        // another state's town within 1.6 times the distance (and 10 km) of the nearest one: too close to call
        if let o = other, o.d < first.d * 1.6 + 10_000 { return (first.t, nil) }
        return (first.t, first.t.state)
    }

    // MARK: where in a query

    /// "coffee in austin" -> what: [coffee], town: Austin. `strong`: the query says that it is a place (a state, a ZIP, "in").
    struct Reading: Equatable { var what: [String]; var town: Town; var strong: Bool; var isAddress: Bool }

    /// Places the whole query names, best first, and the best reading of its end as a place. `exactly`: the whole query is a town with its
    /// state, or a ZIP, and can mean nothing else.
    func parse(_ words: [String], focus: Coordinate?) -> (whole: [Town], exactly: Bool, reading: Reading?) {
        var w = words
        if let n = w.indices.last, n >= 1, w[n] == "c", w[n - 1] == "d" { w.replaceSubrange((n - 1)...n, with: ["dc"]) }   // D.C.
        var zip: Town?
        if let l = w.last, l.count == 5, l.allSatisfy(\.isNumber) {
            zip = towns([l]).first { $0.kind == .zip }
            if w.count == 1 { return (zip.map { [$0] } ?? [], zip != nil, nil) }
            w.removeLast()   // a ZIP the list does not have must not hide the town before it
        }
        // with the state read as a state first ("seattle washington"), then as a town ("coffee washington")
        var forms: [(state: String?, words: [String])] = []
        if let l = w.last, w.count > 1, Self.codes.contains(l) { forms.append((l.uppercased(), Array(w.dropLast()))) }
        for n in 1...3 where w.count > n {
            if let code = SearchIndex.stateCodes[w.suffix(n).joined(separator: "-")] { forms.append((code.uppercased(), Array(w.dropLast(n)))) }
        }
        forms.append((nil, w))
        var whole: [Town] = [], exactly = false, reading: Reading?
        for (state, ws) in forms {
            for n in stride(from: min(5, ws.count), through: 1, by: -1) {
                let found = ranked(towns(Array(ws.suffix(n)), state: state).filter { $0.kind != .zip }, focus, here: n < ws.count ? 3 : 1.5)
                if n == ws.count { if !found.isEmpty { whole = found; exactly = state != nil }; continue }
                guard reading == nil, let best = found.first(where: { $0.kind != .state }) else { continue }
                var what = Array(ws.dropLast(n)), said = state != nil || zip != nil
                if what.count > 1, Self.prepositions.contains(what.last!) { what.removeLast(); said = true }
                let number = SearchIndex.houseNumber(what[0]) != nil
                // "123 main" and "12 n washington" are streets, not places called Main and Washington
                if number, !what.dropFirst().contains(where: { !SearchIndex.directions.contains($0) }) { continue }
                let near = focus.map { SearchIndex.haversine($0, best.location) < 60_000 } ?? false
                guard said || near || best.size >= Self.wellKnown else { continue }
                reading = Reading(what: what, town: zip ?? best, strong: said, isAddress: number)
            }
            if !whole.isEmpty || reading != nil { break }
        }
        if let zip, reading == nil, whole.isEmpty {   // "500 pine st 98101"
            reading = Reading(what: w, town: zip, strong: true, isAddress: SearchIndex.houseNumber(w[0]) != nil)
        }
        if let zip, !whole.isEmpty { whole = [zip]; exactly = true }   // "seattle 98101"
        return (whole, exactly, reading)
    }

    static let prepositions: Set<String> = ["in", "near", "at", "around"]
    /// A town of this many addresses is meant without saying "in" or a state, however far it is.
    static let wellKnown = 3000
    private static let codes = Set(SearchIndex.stateCodes.values)

    /// Largest first, but a namesake close to the user before a larger one far away: up to 10^`here` times larger.
    private func ranked(_ t: [Town], _ focus: Coordinate?, here: Double) -> [Town] {
        func score(_ s: Town) -> Double {
            // "new york" is the city: a state comes after a city of its own name in it
            if s.kind == .state, t.contains(where: { $0.kind == .city && $0.state == s.state }) { return 0 }
            return self.score(s, focus, here)
        }
        return t.map { (score($0), $0) }.sorted { ($1.0, $0.1.id) < ($0.0, $1.1.id) }.map(\.1)
    }

    private func score(_ t: Town, _ focus: Coordinate?, _ here: Double) -> Double {
        log10(Double(t.size) + 10) + (focus.map { here / (1 + SearchIndex.haversine($0, t.location) / 100_000) } ?? 0) + (t.kind == .state ? 0.5 : 0)
    }
}
