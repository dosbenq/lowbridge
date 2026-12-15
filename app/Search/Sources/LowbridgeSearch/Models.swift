import Foundation

/// Types follow docs/interfaces/search.md. All are Codable: the JSON form uses the snake_case keys of the contract.
public struct Coordinate: Codable, Equatable {
    public var lat: Double, lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
}

public enum Kind: String, Codable, CaseIterable {
    case address, street, place, poi   // raw index values 0...3 in place.kind
}

public struct SearchQuery: Codable {
    public var text: String
    public var focus: Coordinate?
    public var bbox: [Double]?        // [min_lon, min_lat, max_lon, max_lat]
    public var kinds: [Kind]?
    public var limit: Int?
    public init(text: String, focus: Coordinate? = nil, bbox: [Double]? = nil, kinds: [Kind]? = nil, limit: Int? = nil) {
        self.text = text; self.focus = focus; self.bbox = bbox; self.kinds = kinds; self.limit = limit
    }
}

public struct SearchResult: Codable {
    public var id: Int
    public var kind: Kind
    public var name: String
    public var context: String
    public var location: Coordinate
    public var distanceM: Double?     // nil without focus; encoded as JSON null
    public var score: Double
    public var osm: String            // "w123456"

    enum CodingKeys: String, CodingKey { case id, kind, name, context, location, distanceM = "distance_m", score, osm }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(kind, forKey: .kind); try c.encode(name, forKey: .name)
        try c.encode(context, forKey: .context); try c.encode(location, forKey: .location)
        try c.encode(distanceM, forKey: .distanceM); try c.encode(score, forKey: .score); try c.encode(osm, forKey: .osm)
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
