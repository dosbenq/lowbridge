import Foundation

/// WW-19: where the app can navigate and search. The shape comes from `world.json` (the manifest at the bucket root,
/// written by `scripts/ww/publish_basemap.sh`), so adding a country is a data change: a new `basemaps` entry with its own
/// `coverage`. Pure logic, no networking: the app reads the manifest (cached copy, else the bundled default).

/// The manifest at the bucket root. Only the parts the app needs to know; unknown keys are ignored.
public struct WorldManifest: Codable, Equatable, Sendable {
    public var schema: Int
    public var version: String
    public var basemaps: [Basemap]
    /// NAV-8: the data set this manifest describes (`scripts/ww/refresh_us.py`). All optional: a manifest written before it, and an app
    /// that predates it, read each other safely (unknown keys are ignored, absent ones are nil).
    public var dataVersion: String?
    public var releasedAt: String?
    public var cells: Cells?
    public var search: Search?
    /// NAV-8b (schema 2): the core data set, and the optional layers on top of it. Absent in a schema 1 manifest; `LayerAvailability`
    /// treats the old top-level `search` entry as the search layer then.
    public var core: Core?
    public var layers: [Layer]?

    private enum CodingKeys: String, CodingKey {
        case schema, version, basemaps, cells, search, core, layers
        case dataVersion = "data_version", releasedAt = "released_at"
    }

    /// What navigating needs and nothing else: the basemap, the routing cells and a small place list. `bytes` is their total.
    public struct Core: Codable, Equatable, Sendable {
        public var version: String
        public var bytes: Int64?
        public var cellsVersion: String?
        public var places: PlaceList?
        private enum CodingKeys: String, CodingKey { case version, bytes, places, cellsVersion = "cells_version" }
    }

    /// States, cities and ZIP codes, a few MB: enough to find a town or ZIP with no search layer.
    public struct PlaceList: Codable, Equatable, Sendable {
        public var file: String
        public var bytes: Int64?
        public var sha256: String?
    }

    /// An optional data layer: its own files, version and credits; a layer can be added or removed without touching the core.
    public struct Layer: Codable, Equatable, Sendable {
        public struct File: Codable, Equatable, Sendable {
            public var file: String
            public var bytes: Int64?
            public var sha256: String?
        }
        public var id: String
        public var title: String?
        public var version: String
        public var kind: String?          // "search", "addresses", "speeds", "cells", ...
        public var base: String?          // folder under the bucket root
        public var bytes: Int64?          // all files of the layer, members of an index included
        public var files: [File]?
        public var required: Bool?        // false for every layer today
        public var minApp: String?        // oldest app build that reads this layer
        public var credits: [String]?     // what the About screen must credit while the layer is on
        public var dependsOn: [String]?
        private enum CodingKeys: String, CodingKey {
            case id, title, version, kind, base, bytes, files, required, credits
            case minApp = "min_app", dependsOn = "depends_on"
        }
    }

    /// The graph cells under `cells/<version>/` (docs/interfaces/graph_cells.md).
    public struct Cells: Codable, Equatable, Sendable {
        public var version: String
        public var cells: Int?
        public var osmDate: String?
        private enum CodingKeys: String, CodingKey { case version, cells, osmDate = "osm_date" }
    }

    /// The sharded search set: `index` is the key of its `shards.json` under the bucket root.
    public struct Search: Codable, Equatable, Sendable {
        public var version: String
        public var index: String?
        public var shards: Int?
        public var bytes: Int64?
    }

    public struct Basemap: Codable, Equatable, Sendable {
        public var id: String
        public var file: String?      // path relative to the bucket root; nil in the bundled coverage-only default
        public var bytes: Int64?
        public var sha256: String?
        public var minzoom: Int?
        public var maxzoom: Int?
        public var coverage: Shape    // GeoJSON Polygon or MultiPolygon, longitude -180 to 180
    }

    /// Where navigation and search work: the union of every basemap's coverage.
    public var coverage: Coverage { Coverage(basemaps.flatMap { $0.coverage.polygons }) }

    public static func decode(_ data: Data) throws -> WorldManifest { try JSONDecoder().decode(WorldManifest.self, from: data) }
}

/// A GeoJSON geometry: `{"type": "Polygon" | "MultiPolygon", "coordinates": ...}`.
public struct Shape: Codable, Equatable, Sendable {
    /// Each polygon is an outer ring then holes; a ring is [lon, lat] pairs.
    public var polygons: [[[[Double]]]]

    public init(polygons: [[[[Double]]]]) { self.polygons = polygons }

    private enum Keys: String, CodingKey { case type, coordinates }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "Polygon": polygons = [try c.decode([[[Double]]].self, forKey: .coordinates)]
        case "MultiPolygon": polygons = try c.decode([[[[Double]]]].self, forKey: .coordinates)
        case let t: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unsupported geometry \(t)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode("MultiPolygon", forKey: .type)
        try c.encode(polygons, forKey: .coordinates)
    }
}

/// Point-in-polygon over a set of polygons (even-odd, so holes work). A bounding box per polygon keeps a lookup to a few
/// ring scans; the US shape has about 1,600 points.
public struct Coverage: Sendable {
    private struct Poly: Sendable { var rings: [[(lon: Double, lat: Double)]]; var minLon, maxLon, minLat, maxLat: Double }
    private let polys: [Poly]

    public init(_ polygons: [[[[Double]]]]) {
        polys = polygons.compactMap { rings in
            let r = rings.map { $0.compactMap { $0.count >= 2 ? (lon: $0[0], lat: $0[1]) : nil } }.filter { $0.count >= 3 }
            let pts = r.flatMap { $0 }
            guard let first = pts.first else { return nil }
            var p = Poly(rings: r, minLon: first.lon, maxLon: first.lon, minLat: first.lat, maxLat: first.lat)
            for q in pts { p.minLon = min(p.minLon, q.lon); p.maxLon = max(p.maxLon, q.lon); p.minLat = min(p.minLat, q.lat); p.maxLat = max(p.maxLat, q.lat) }
            return p
        }
    }

    public var isEmpty: Bool { polys.isEmpty }

    /// Longitude is wrapped to -180...180 first (MapLibre can report 190 after a pan past the antimeridian).
    public func contains(lat: Double, lon: Double) -> Bool {
        var x = lon.truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 } else if x < -180 { x += 360 }
        for p in polys where x >= p.minLon && x <= p.maxLon && lat >= p.minLat && lat <= p.maxLat {
            var inside = false
            for ring in p.rings {
                var j = ring.count - 1
                for i in 0..<ring.count {
                    let a = ring[i], b = ring[j]
                    if (a.lat > lat) != (b.lat > lat), x < (b.lon - a.lon) * (lat - a.lat) / (b.lat - a.lat) + a.lon { inside.toggle() }
                    j = i
                }
            }
            if inside { return true }
        }
        return false
    }
}

/// How the app words "not here yet", in one place so the banner, search, routing and the hint agree.
public enum OutsideCoverage {
    public static let banner = "Map detail and navigation are not available here yet"
    public static let search = "Search is not available here yet. The map shows the whole world; search and navigation start in the United States."
    public static let route = "Navigation is not available here yet: both ends of a trip must be in the United States."
    public static let hint = "Navigation and search are not available here yet. Scroll back to the United States to plan a trip."
    /// The map shows the world skeleton to this zoom (z6); past it, outside the coverage, there is no more detail.
    public static let bannerZoom = 6.0
}
