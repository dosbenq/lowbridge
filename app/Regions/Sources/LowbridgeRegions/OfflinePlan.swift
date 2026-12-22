import Foundation

/// NAV-5: what a "save this area" or "save this trip" has to fetch, worked out before anything downloads so the screen can show
/// the size first. Pure geometry over `cells.json` and the basemap's directory; no network here.

public struct GeoPoint: Codable, Hashable, Sendable {
    public var lat: Double, lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
}

public struct TileID: Hashable, Comparable, Codable, Sendable {
    public var z: Int, x: Int, y: Int
    public init(z: Int, x: Int, y: Int) { self.z = z; self.x = x; self.y = y }
    public static func < (a: TileID, b: TileID) -> Bool { (a.z, a.x, a.y) < (b.z, b.x, b.y) }
    /// The key a pinned basemap tile has in the tile cache: no data version, so a saved area still draws when the version string is
    /// "pending" (no manifest yet) or has moved on.
    public var pinKey: String { "t/\(z)/\(x)/\(y)" }
}

public enum Slippy {
    public static func tile(lat: Double, lon: Double, z: Int) -> (x: Int, y: Int) {
        let n = Double(1 << z), la = min(max(lat, -85.0511), 85.0511) * .pi / 180
        let x = Int(((lon + 180) / 360 * n).rounded(.down)), y = Int(((1 - log(tan(la) + 1 / cos(la)) / .pi) / 2 * n).rounded(.down))
        return (min(max(x, 0), (1 << z) - 1), min(max(y, 0), (1 << z) - 1))
    }

    public static func distanceKm(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let dy = (a.lat - b.lat) * 110.574, dx = (a.lon - b.lon) * 111.32 * cos((a.lat + b.lat) / 2 * .pi / 180)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// The line with a point at least every `stepKm`, and the distance from its start of each point.
    public static func densify(_ line: [GeoPoint], stepKm: Double) -> [(p: GeoPoint, km: Double)] {
        guard var prev = line.first else { return [] }
        var out = [(prev, 0.0)], run = 0.0
        for q in line.dropFirst() {
            let d = distanceKm(prev, q), n = max(1, Int((d / stepKm).rounded(.up)))
            for i in 1...n {
                let f = Double(i) / Double(n)
                out.append((GeoPoint(lat: prev.lat + (q.lat - prev.lat) * f, lon: prev.lon + (q.lon - prev.lon) * f), run + d * f))
            }
            run += d; prev = q
        }
        return out
    }

    public static func length(_ line: [GeoPoint]) -> Double { densify(line, stepKm: 1e9).last?.km ?? 0 }

    /// Every tile at zoom `z` that touches the box `[west, south, east, north]`.
    public static func tiles(bbox b: [Double], z: Int) -> [TileID] {
        let a = tile(lat: b[3], lon: b[0], z: z), c = tile(lat: b[1], lon: b[2], z: z)
        var out: [TileID] = []
        for x in a.x...max(a.x, c.x) { for y in a.y...max(a.y, c.y) { out.append(TileID(z: z, x: x, y: y)) } }
        return out
    }

    public static func pad(_ b: [Double], km: Double) -> [Double] {
        let dlat = km / 110.574, dlon = km / (111.32 * cos((b[1] + b[3]) / 2 * .pi / 180))
        return [b[0] - dlon, b[1] - dlat, b[2] + dlon, b[3] + dlat]
    }

    /// Tiles at `z` within about `km` of the line, each with the first distance along the line at which it is touched.
    public static func tilesNear(_ line: [GeoPoint], km: Double, z: Int, stepKm: Double? = nil) -> [TileID: Double] {
        var out: [TileID: Double] = [:]
        let tileKm = 40075.0 * cos((line.first?.lat ?? 0) * .pi / 180) / Double(1 << z)
        for (p, d) in densify(line, stepKm: stepKm ?? max(0.5, min(tileKm / 2, 10))) {
            for t in tiles(bbox: pad([p.lon, p.lat, p.lon, p.lat], km: km), z: z) where out[t] == nil { out[t] = d }
        }
        return out
    }
}

/// The rows of `cells.json` the planner needs (it never reads a cell).
public struct CellDirectory: Sendable {
    public struct Row: Sendable, Hashable {
        public var key: String, level: String, zoom: Int, x: Int, y: Int, size: Int, sha256: String
        /// `local/10/282/404.cell.xz`: the path `CellArchive.file` takes.
        public var path: String { key + ".cell.xz" }
    }
    public var levels: [String: Int] = [:]
    public var rows: [String: Row] = [:]

    public init(json: Data) throws {
        struct Index: Decodable {
            struct Level: Decodable { var zoom: Int }
            struct R: Decodable { var key: String, level: String, zoom: Int, x: Int, y: Int, size: Int, sha256: String }
            var levels: [String: Level], cells: [R]
        }
        let i = try JSONDecoder().decode(Index.self, from: json)
        levels = i.levels.mapValues(\.zoom)
        for c in i.cells { rows[c.key] = Row(key: c.key, level: c.level, zoom: c.zoom, x: c.x, y: c.y, size: c.size, sha256: c.sha256) }
    }

    func lookup(level: String, x: Int, y: Int) -> Row? { rows["\(level)/\(levels[level] ?? -1)/\(x)/\(y)"] }

    /// Cells of one level touching the box.
    public func cells(level: String, bbox: [Double]) -> [Row] {
        guard let z = levels[level] else { return [] }
        return Slippy.tiles(bbox: bbox, z: z).compactMap { lookup(level: level, x: $0.x, y: $0.y) }
    }

    /// Cells of one level within `km` of the line, with the distance along the line of the first touch.
    public func cells(level: String, near line: [GeoPoint], km: Double) -> [(Row, Double)] {
        guard let z = levels[level] else { return [] }
        return Slippy.tilesNear(line, km: km, z: z).compactMap { t, d in lookup(level: level, x: t.x, y: t.y).map { ($0, d) } }
    }
}

/// One thing to fetch.
public struct SaveItem: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable { case tile, cell }
    public var kind: Kind
    /// The pin key in the cache that will hold it.
    public var key: String
    /// A tile's id, or a cell's `local/10/x/y` path.
    public var tile: TileID?
    public var path: String?
    public var bytes: Int
    /// Distance along the route of the first place that needs it (0 for an area).
    public var km: Double
    public var sha256: String?
    public init(kind: Kind, key: String, tile: TileID?, path: String?, bytes: Int, km: Double, sha256: String?) {
        self.kind = kind; self.key = key; self.tile = tile; self.path = path; self.bytes = bytes; self.km = km; self.sha256 = sha256
    }
}

public struct SavePlan: Sendable {
    public var items: [SaveItem]
    public init(items: [SaveItem]) { self.items = items }
    public var tileBytes: Int { items.filter { $0.kind == .tile }.reduce(0) { $0 + $1.bytes } }
    public var cellBytes: Int { items.filter { $0.kind == .cell }.reduce(0) { $0 + $1.bytes } }
    public var totalBytes: Int { tileBytes + cellBytes }
    public var tileCount: Int { items.filter { $0.kind == .tile }.count }
    public var cellCount: Int { items.filter { $0.kind == .cell }.count }
}

public enum OfflinePlanner {
    /// An update of saved cells against a new `cells.json`: the cell with the same sha256 is not downloaded again (its bytes are
    /// re-keyed under the new data version), a changed one is, a cell the new set no longer has is dropped.
    public struct CellUpdate: Sendable, Equatable { public var unchanged: [String], changed: [String], removed: [String] }
    public static func cellUpdate(saved: [String: String], new: CellDirectory) -> CellUpdate {
        var u = CellUpdate(unchanged: [], changed: [], removed: [])
        for (k, sha) in saved.sorted(by: { $0.key < $1.key }) {
            if let r = new.rows[k] { if r.sha256 == sha { u.unchanged.append(k) } else { u.changed.append(k) } } else { u.removed.append(k) }
        }
        return u
    }

    /// Highest basemap zoom saved. The tiles are z14 (Protomaps v4); deeper is the app overzooming.
    public static let maxZoom = 14
    /// How far around the box the cell levels reach: the router follows a road out of the saved box a long way when it searches.
    public static let areaCellPadKm = 15.0

    /// `tileLength(z,x,y)`: the stored size of the tile, 0 when the basemap has no tile there, nil to skip asking.
    public typealias TileLength = @Sendable (TileID) async -> Int?

    /// A box: all tiles of it at every zoom up to `maxZoom`, and the cells of every level that touch it padded by `areaCellPadKm`.
    public static func area(bbox: [Double], cells: CellDirectory?, tileLength: TileLength, minZoom: Int = 0, maxZoom: Int = OfflinePlanner.maxZoom) async -> SavePlan {
        var items: [SaveItem] = []
        for z in minZoom...maxZoom {
            for t in Slippy.tiles(bbox: bbox, z: z) { if let i = await tileItem(t, 0, tileLength) { items.append(i) } }
        }
        if let cells { items += cellItems(for: cells.levels.keys.sorted().flatMap { cells.cells(level: $0, bbox: Slippy.pad(bbox, km: areaCellPadKm)).map { ($0, 0.0) } }) }
        return SavePlan(items: items)
    }

    /// Radius of the basemap corridor of a trip by zoom: detail near the road, a coarse picture further out.
    public static func tileRadiusKm(z: Int) -> Double { z >= 12 ? 2.5 : z >= 9 ? 6 : 20 }
    /// The ends of a trip get a whole neighbourhood at full detail.
    public static let endRadiusKm = 8.0

    /// A route: the basemap along it and around both ends, the cells the router needed (`routeCells`, recorded from a real route) and
    /// the local cells 3 km either side of the line for reroutes. `routeCells` are paths such as `local/10/282/404.cell.xz` or keys.
    public static func trip(line: [GeoPoint], cells: CellDirectory?, routeCellKeys: Set<String> = [], tileLength: TileLength, minZoom: Int = 0,
                            maxZoom: Int = OfflinePlanner.maxZoom) async -> SavePlan {
        guard let first = line.first, let last = line.last else { return SavePlan(items: []) }
        var items: [SaveItem] = [], seen = Set<TileID>()
        for z in minZoom...maxZoom {
            var near = Slippy.tilesNear(line, km: tileRadiusKm(z: z), z: z)
            if z >= 9 { for e in [first, last] { for (t, _) in Slippy.tilesNear([e], km: endRadiusKm, z: z) where near[t] == nil { near[t] = near.isEmpty ? 0 : (e == first ? 0 : Slippy.length(line)) } } }
            for (t, d) in near.sorted(by: { $0.value < $1.value }) where seen.insert(t).inserted {
                if let i = await tileItem(t, d, tileLength) { items.append(i) }
            }
        }
        if let cells {
            var picked: [String: (CellDirectory.Row, Double)] = [:]
            for level in cells.levels.keys.sorted() {
                for (r, d) in cells.cells(level: level, near: line, km: level == "local" ? 3 : 0) { picked[r.key] = (r, d) }
            }
            for k in routeCellKeys {
                let key = k.hasSuffix(".cell.xz") ? String(k.dropLast(8)) : k
                if let r = cells.rows[key], picked[key] == nil { picked[key] = (r, 0) }
            }
            items += cellItems(for: picked.values.sorted { $0.1 < $1.1 }.map { ($0.0, $0.1) })
        }
        return SavePlan(items: items)
    }

    static func tileItem(_ t: TileID, _ km: Double, _ length: TileLength) async -> SaveItem? {
        guard let n = await length(t) else { return nil }
        return SaveItem(kind: .tile, key: t.pinKey, tile: t, path: nil, bytes: n, km: km, sha256: nil)
    }

    static func cellItems(for rows: [(CellDirectory.Row, Double)]) -> [SaveItem] {
        var seen = Set<String>()
        return rows.compactMap { r, d in
            seen.insert(r.key).inserted ? SaveItem(kind: .cell, key: r.key, tile: nil, path: r.path, bytes: r.size, km: d, sha256: r.sha256) : nil
        }
    }
}
