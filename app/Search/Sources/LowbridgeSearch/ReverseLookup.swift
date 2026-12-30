import Foundation
import SQLite3

/// NAV-21 (US-18, US-19): what is at a point, for a place card, a dropped pin and "where am I". Offline for every area whose shards
/// are on the phone. This file only adds to `SearchIndex` and `PlaceFinder`: the readers of the address layers stay where they are.

/// A named place near a point, with what the index knows about it.
public struct NearbyPlace: Sendable {
    public var result: SearchResult
    /// `place.detail` (first of amenity, tourism, healthcare, shop, ...): "stadium", "cafe". "" when the file has none.
    public var detail: String
    /// "Stadium", "Coffee": the stop category it is in, else the detail made readable, else nil.
    public var category: String?
}

/// The words for a point: the nearest door when there is one, and the town and state.
public struct PlaceDescription: Sendable, Equatable {
    /// "123 Main Street" (the nearest door within the radius), nil when the address layers have none there.
    public var door: String?
    /// How far the door is from the point, metres.
    public var doorM: Double?
    /// "Durham", from the door's own line, else the nearest town of the place list.
    public var town: String?
    /// "NC"; the state of the nearest town of the place list (near a border that can be the neighbour's).
    public var state: String?
    public var postcode: String?

    /// "123 Main Street, Durham NC", or with `street` ("Hillsborough Road", from the road graph) when there is no door; nil with neither.
    public func line(street: String? = nil) -> String? {
        guard let first = door ?? street else { return nil }
        let place = [town, state].compactMap { $0 }.joined(separator: " ")
        return place.isEmpty ? first : first + ", " + place
    }
}

extension SearchIndex {
    /// The named place (a POI, not an address or a bare street) nearest to a point within `withinM` metres, or nil.
    public func nearestPlace(to c: Coordinate, withinM: Double = 40) throws -> NearbyPlace? {
        try places(near: c, withinM: withinM).first
    }

    /// Every named place within `withinM` metres, the closest first ("Also at this spot").
    public func places(near c: Coordinate, withinM: Double) throws -> [NearbyPlace] {
        let dLat = withinM / 111_195, dLon = dLat / max(cos(c.lat * .pi / 180), 0.05)
        let found: [NearbyPlace] = try each { p in
            let tags = p.hasPoiTags
            let sql = """
                SELECT p.id, p.name, p.context, p.detail, p.lat_e7, p.lon_e7, p.rank, p.osm_type, p.osm_id, \(tags ? "t.amenity, t.shop, t.cuisine, t.brand, t.brand_wikidata, \(p.hasTourism ? "t.tourism" : "''")" : "'', '', '', '', '', ''")
                FROM place p \(tags ? "LEFT JOIN poi_tag t ON t.id = p.id" : "")
                WHERE p.kind = 3 AND p.lat_e7 BETWEEN ?1 AND ?2 AND p.lon_e7 BETWEEN ?3 AND ?4
                """
            return try p.rows(sql, bind: { st in
                for (i, v) in [c.lat - dLat, c.lat + dLat, c.lon - dLon, c.lon + dLon].enumerated() { sqlite3_bind_int64(st, Int32(i + 1), Int64(v * 1e7)) }
            }) { st -> NearbyPlace? in
                func opt(_ i: Int32) -> String? { let s = Self.text(st, i); return s.isEmpty ? nil : s }
                let loc = Coordinate(lat: Double(sqlite3_column_int64(st, 4)) / 1e7, lon: Double(sqlite3_column_int64(st, 5)) / 1e7)
                var r = SearchResult(id: Int(sqlite3_column_int64(st, 0)), kind: .poi, name: Self.text(st, 1), context: Self.text(st, 2), location: loc,
                                     distanceM: Self.haversine(c, loc), score: 0, osm: Self.text(st, 7) + String(sqlite3_column_int64(st, 8)))
                r.rank = Int(sqlite3_column_int(st, 6))
                let t = PoiTags(amenity: opt(9), shop: opt(10), cuisine: opt(11), brand: opt(12), brandWikidata: opt(13), tourism: opt(14))
                if tags { r.poi = t }
                let detail = Self.text(st, 3)
                return NearbyPlace(result: r, detail: detail, category: Self.categoryLabel(t, detail: detail))
            }
        }
        // the closest one wins; between equals the better-known (a ballpark before the car park beside it), then the id
        return found.filter { $0.result.distanceM! <= withinM && !$0.result.name.isEmpty }
            .sorted { (round($0.result.distanceM!), -$0.result.rank, $0.result.id) < (round($1.result.distanceM!), -$1.result.rank, $1.result.id) }
    }

    /// "Coffee", "Gas station": the stop category the tags fall in, else the OSM value spelled out ("stadium" -> "Stadium").
    static func categoryLabel(_ t: PoiTags, detail: String) -> String? {
        if let c = (StopCategories.all + StopCategories.food + StopCategories.travel).first(where: { $0.matches(amenity: t.amenity ?? "", shop: t.shop ?? "", cuisine: t.cuisine ?? "", tourism: t.tourism ?? "") }) { return c.label }
        let raw = [t.amenity, t.tourism, t.shop, detail.split(separator: "=").last.map(String.init)].compactMap { $0 }.first { !$0.isEmpty && $0 != "yes" }
        return raw.map { $0.replacingOccurrences(of: "_", with: " ").capitalized.replacingOccurrences(of: "Atm", with: "ATM") }
    }
}

extension PlaceFinder {
    /// The index over the shards around a point (the installed region's when the point is in it); fetched when missing, as search does.
    func localIndex(_ c: Coordinate, km: Double) async throws -> SearchIndex { try await index(around: [c], km: km, maxShards: 8) }

    /// The named places around a point, the closest first.
    public func places(around c: Coordinate, withinM: Double) async throws -> [NearbyPlace] {
        let i = try await localIndex(c, km: withinM / 1000 + 0.05)
        return try i.places(near: c, withinM: withinM)
    }

    /// The named place under a point (a tap on a building or a label), within `withinM` metres, or nil.
    public func place(at c: Coordinate, withinM: Double = 40) async throws -> NearbyPlace? {
        let i = try await localIndex(c, km: withinM / 1000 + 0.05)
        return try i.nearestPlace(to: c, withinM: withinM)
    }

    /// The town and state of a point from the place list that ships with the app: no shards, no network, instant.
    public func locality(at c: Coordinate) -> PlaceDescription {
        var d = PlaceDescription()
        if let t = gazetteer?.nearestWithState(to: c) { d.town = t.town.name; d.state = t.state }
        return d
    }

    /// The words for a point: the nearest door within `withinM` metres (default 150), and the town and state. Never throws for missing data:
    /// without shards for the area the answer has no door, and the town and state come from the place list that ships with the app.
    public func describe(at c: Coordinate, withinM: Double = 150) async -> PlaceDescription {
        var d = PlaceDescription()
        if let r = try? await address(at: c, withinM: withinM) {
            d.door = r.name; d.doorM = r.distanceM
            let parts = r.context.split(separator: " ").map(String.init)
            if let z = parts.last, z.count == 5, z.allSatisfy(\.isNumber) { d.postcode = z; d.town = parts.dropLast().joined(separator: " ") } else { d.town = r.context }
            if d.town?.isEmpty == true { d.town = nil }
        }
        let t = gazetteer?.nearestWithState(to: c)
        d.state = t?.state  // nil near a state line: the address then has no state rather than possibly the neighbour's
        if d.town == nil { d.town = t?.town.name }
        return d
    }
}
