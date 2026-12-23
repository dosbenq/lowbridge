import Foundation

/// Types follow docs/interfaces/search.md. All are Codable: the JSON form uses the snake_case keys of the contract.
public struct Coordinate: Codable, Equatable, Sendable {
    public var lat: Double, lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
}

public enum Kind: String, Codable, CaseIterable, Sendable {
    case address, street, place, poi   // raw index values 0...3 in place.kind
}

public struct SearchQuery: Codable, Sendable {
    public var text: String
    public var focus: Coordinate?
    public var bbox: [Double]?        // [min_lon, min_lat, max_lon, max_lat]
    public var kinds: [Kind]?
    public var limit: Int?
    /// Stop category id (`StopCategories.all`, search.md v1.1). When set, `text` is ignored and the nearest places of
    /// that category are returned. When nil, a `text` that is exactly a category phrase ("gas station") is resolved.
    public var category: String?
    /// False: no readings of the words as a town name, a category in a town or a loose typo (search.md, "Around the name"). For callers
    /// that judge themselves whether a result is what was said, such as the voice trip planner. nil means true.
    public var readings: Bool? = nil
    public init(text: String, focus: Coordinate? = nil, bbox: [Double]? = nil, kinds: [Kind]? = nil, limit: Int? = nil,
                category: String? = nil) {
        self.text = text; self.focus = focus; self.bbox = bbox; self.kinds = kinds; self.limit = limit; self.category = category
    }
}

/// Raw OSM tags of a POI (search.md v1.1); empty strings are left out of the JSON as null.
public struct PoiTags: Codable, Equatable, Sendable {
    public var amenity: String?, shop: String?, cuisine: String?, brand: String?, brandWikidata: String?
    public var tourism: String? = nil   // v1.2; nil in older indexes
    enum CodingKeys: String, CodingKey { case amenity, shop, cuisine, brand, brandWikidata = "brand_wikidata", tourism }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(amenity, forKey: .amenity); try c.encode(shop, forKey: .shop); try c.encode(cuisine, forKey: .cuisine)
        try c.encode(brand, forKey: .brand); try c.encode(brandWikidata, forKey: .brandWikidata)
        try c.encode(tourism, forKey: .tourism)
    }
}

public struct SearchResult: Codable, Sendable {
    public var id: Int
    public var kind: Kind
    public var name: String
    public var context: String
    public var location: Coordinate
    public var distanceM: Double?     // nil without focus; encoded as JSON null
    public var score: Double
    public var osm: String            // "w123456"
    public var category: String? = nil  // id of the stop category this result was matched through (v1.1)
    public var poi: PoiTags? = nil      // POI tags; nil for non-POIs and for indexes without poi_tag (v1.1)
    /// v1.3 (LB-084): "osm", or "overture" for a place from Overture Maps Places (`place.source`); "osm" in older indexes.
    public var source: String = "osm"
    /// v1.3: credit line to show with a place from Overture ("Place data: Overture Maps Foundation, Foursquare"), else nil.
    public var attribution: String? = nil
    /// Static importance 0-100 from the index (places by population and type, POIs by type). Not part of the JSON contract.
    public var rank: Int = 0

    enum CodingKeys: String, CodingKey { case id, kind, name, context, location, distanceM = "distance_m", score, osm, category, poi, source, attribution }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(kind, forKey: .kind); try c.encode(name, forKey: .name)
        try c.encode(context, forKey: .context); try c.encode(location, forKey: .location)
        try c.encode(distanceM, forKey: .distanceM); try c.encode(score, forKey: .score); try c.encode(osm, forKey: .osm)
        try c.encode(category, forKey: .category); try c.encode(poi, forKey: .poi)
        try c.encode(source, forKey: .source); try c.encode(attribution, forKey: .attribution)
    }
}

/// Decoding tolerates JSON written before v1.3 (no `source` / `attribution`) and before v1.1 (no `category` / `poi`).
extension SearchResult {
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(Int.self, forKey: .id), kind: try c.decode(Kind.self, forKey: .kind), name: try c.decode(String.self, forKey: .name),
                  context: try c.decode(String.self, forKey: .context), location: try c.decode(Coordinate.self, forKey: .location),
                  distanceM: try c.decodeIfPresent(Double.self, forKey: .distanceM), score: try c.decode(Double.self, forKey: .score),
                  osm: try c.decode(String.self, forKey: .osm))
        category = try c.decodeIfPresent(String.self, forKey: .category)
        poi = try c.decodeIfPresent(PoiTags.self, forKey: .poi)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "osm"
        attribution = try c.decodeIfPresent(String.self, forKey: .attribution)
    }
}

public struct SearchResponse: Codable {
    public struct IndexInfo: Codable { public var region: String; public var osmTimestamp: String
        enum CodingKeys: String, CodingKey { case region, osmTimestamp = "osm_timestamp" } }
    public struct Meta: Codable { public var computeMs: Double; public var index: IndexInfo
        enum CodingKeys: String, CodingKey { case computeMs = "compute_ms", index } }
    public var results: [SearchResult]
    public var meta: Meta
}

public enum SearchError: Error, CustomStringConvertible {
    case indexMissing(String), indexVersion(String), invalidQuery(String)
    public var code: String {
        switch self { case .indexMissing: return "index_missing"; case .indexVersion: return "index_version"
                      case .invalidQuery: return "invalid_query" }
    }
    public var message: String {
        switch self { case .indexMissing(let m), .indexVersion(let m), .invalidQuery(let m): return m }
    }
    public var description: String { "\(code): \(message)" }
    /// JSON form: {"error": {"code", "message"}}
    public var json: String {
        let d = try? JSONSerialization.data(withJSONObject: ["error": ["code": code, "message": message]])
        return d.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
