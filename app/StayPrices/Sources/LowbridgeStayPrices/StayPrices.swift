import Foundation

/// Rough nightly USD stay price estimates by US Census division, plus booking deep-link templates.
/// Every figure is an estimate from general knowledge, not a live price. See docs/interfaces/stay_prices.md.
public enum StayPrices {
    public static let schema = "lowbridge.stayprices.v1"
    public static let sourceNote = "rough estimate, not live prices"

    /// The bundled table, keyed by region, type and season. Empty only if the bundled JSON cannot be read (a test checks it is not).
    static let table: [Key: StayPriceBand] = {
        guard let url = Bundle.module.url(forResource: "stayprices", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(StayPricesFile.self, from: data),
              file.schema == schema else { return [:] }
        var out: [Key: StayPriceBand] = [:]
        for band in file.records { out[Key(band.region, band.type, band.season)] = band }
        return out
    }()

    /// The estimate band for a region, stay type and season, or nil if the bundled table has no such record.
    public static func estimate(region: StayRegion, type: StayType, season: StaySeason) -> StayPriceBand? {
        table[Key(region, type, season)]
    }

    /// The US Census division containing a coordinate, or nil outside the 50 states and DC.
    /// Accuracy: nearest-state lookup against approximate state centroids, so points near a state line can get a
    /// neighbouring state's division (and a point near a state's edge may be assigned a neighbour). Good enough for
    /// a regional price band; not a boundary test.
    public static func region(forLat lat: Double, lon: Double) -> StayRegion? {
        guard lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon),
              inUSBoxes(lat: lat, lon: lon) else { return nil }
        var best: (distance: Double, region: StayRegion)?
        for c in stateCentroids {
            // Equirectangular distance: scale longitude by cos(latitude) so east-west gaps are not overstated.
            let dLat = lat - c.lat
            let dLon = (lon - c.lon) * cos(lat * .pi / 180)
            let d = dLat * dLat + dLon * dLon
            if best == nil || d < best!.distance { best = (d, c.region) }
        }
        return best?.region
    }

    /// Coarse bounding boxes for the contiguous US, Alaska and Hawaii (outside these, no region).
    private static func inUSBoxes(lat: Double, lon: Double) -> Bool {
        let boxes: [(latMin: Double, latMax: Double, lonMin: Double, lonMax: Double)] = [
            (24.5, 49.5, -125.0, -66.9),   // contiguous US
            (51.0, 72.0, -180.0, -129.0),  // Alaska (mainland and west of the antimeridian)
            (18.5, 22.5, -160.5, -154.5),  // Hawaii
        ]
        return boxes.contains { lat >= $0.latMin && lat <= $0.latMax && lon >= $0.lonMin && lon <= $0.lonMax }
    }

    struct Key: Hashable {
        let region: StayRegion
        let type: StayType
        let season: StaySeason
        init(_ r: StayRegion, _ t: StayType, _ s: StaySeason) { region = r; type = t; season = s }
    }
}

public enum StayRegion: String, CaseIterable, Codable {
    case newEngland = "new-england"
    case middleAtlantic = "middle-atlantic"
    case eastNorthCentral = "east-north-central"
    case westNorthCentral = "west-north-central"
    case southAtlantic = "south-atlantic"
    case eastSouthCentral = "east-south-central"
    case westSouthCentral = "west-south-central"
    case mountain = "mountain"
    case pacific = "pacific"
}

public enum StayType: String, CaseIterable, Codable {
    case campground
    case budgetMotel = "budget-motel"
    case midrangeHotel = "midrange-hotel"
    case upscaleHotel = "upscale-hotel"
    case vacationRental = "vacation-rental"
}

public enum StaySeason: String, CaseIterable, Codable {
    case offSeason = "off-season"
    case peak = "peak"
}

/// One estimate: nightly USD low / typical / high. `isEstimate` is always true; decoding rejects a record where it is not.
public struct StayPriceBand: Codable, Equatable {
    public let region: StayRegion
    public let type: StayType
    public let season: StaySeason
    public let low: Int
    public let typical: Int
    public let high: Int
    public let currency: String
    public let isEstimate: Bool
    public let source: String

    public init(region: StayRegion, type: StayType, season: StaySeason, low: Int, typical: Int, high: Int,
                currency: String = "USD", isEstimate: Bool = true, source: String = StayPrices.sourceNote) {
        self.region = region; self.type = type; self.season = season
        self.low = low; self.typical = typical; self.high = high
        self.currency = currency; self.isEstimate = isEstimate; self.source = source
    }

    /// True when low <= typical <= high.
    public var isOrdered: Bool { low <= typical && typical <= high }

    private enum CodingKeys: String, CodingKey { case region, type, season, low, typical, high, currency, isEstimate, source }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let estimate = try c.decode(Bool.self, forKey: .isEstimate)
        guard estimate else {
            throw DecodingError.dataCorruptedError(forKey: .isEstimate, in: c, debugDescription: "stay prices are estimates: isEstimate must be true")
        }
        region = try c.decode(StayRegion.self, forKey: .region)
        type = try c.decode(StayType.self, forKey: .type)
        season = try c.decode(StaySeason.self, forKey: .season)
        low = try c.decode(Int.self, forKey: .low)
        typical = try c.decode(Int.self, forKey: .typical)
        high = try c.decode(Int.self, forKey: .high)
        currency = try c.decode(String.self, forKey: .currency)
        isEstimate = estimate
        source = try c.decode(String.self, forKey: .source)
    }
}

struct StayPricesFile: Decodable {
    let schema: String
    let records: [StayPriceBand]
}

struct StateCentroid {
    let abbr: String
    let region: StayRegion
    let lat: Double
    let lon: Double
}

/// Approximate state centres (not the geographic centroids of the boundaries; chosen so nearest-centre works well).
let stateCentroids: [StateCentroid] = [
    .init(abbr: "CT", region: .newEngland, lat: 41.6, lon: -72.7),
    .init(abbr: "ME", region: .newEngland, lat: 45.3, lon: -69.2),
    .init(abbr: "MA", region: .newEngland, lat: 42.3, lon: -71.8),
    .init(abbr: "NH", region: .newEngland, lat: 43.7, lon: -71.6),
    .init(abbr: "RI", region: .newEngland, lat: 41.7, lon: -71.5),
    .init(abbr: "VT", region: .newEngland, lat: 44.0, lon: -72.7),
    .init(abbr: "NJ", region: .middleAtlantic, lat: 40.2, lon: -74.7),
    .init(abbr: "NY", region: .middleAtlantic, lat: 42.9, lon: -75.5),
    .init(abbr: "PA", region: .middleAtlantic, lat: 40.9, lon: -77.8),
    .init(abbr: "IL", region: .eastNorthCentral, lat: 40.0, lon: -89.2),
    .init(abbr: "IN", region: .eastNorthCentral, lat: 39.9, lon: -86.3),
    .init(abbr: "MI", region: .eastNorthCentral, lat: 44.3, lon: -85.4),
    .init(abbr: "OH", region: .eastNorthCentral, lat: 40.3, lon: -82.8),
    .init(abbr: "WI", region: .eastNorthCentral, lat: 44.6, lon: -89.9),
    .init(abbr: "IA", region: .westNorthCentral, lat: 42.0, lon: -93.5),
    .init(abbr: "KS", region: .westNorthCentral, lat: 38.5, lon: -98.4),
    .init(abbr: "MN", region: .westNorthCentral, lat: 46.3, lon: -94.3),
    .init(abbr: "MO", region: .westNorthCentral, lat: 38.4, lon: -92.5),
    .init(abbr: "NE", region: .westNorthCentral, lat: 41.5, lon: -99.8),
    .init(abbr: "ND", region: .westNorthCentral, lat: 47.5, lon: -100.5),
    .init(abbr: "SD", region: .westNorthCentral, lat: 44.4, lon: -100.2),
    .init(abbr: "DE", region: .southAtlantic, lat: 39.0, lon: -75.5),
    .init(abbr: "DC", region: .southAtlantic, lat: 38.9, lon: -77.0),
    .init(abbr: "FL", region: .southAtlantic, lat: 28.6, lon: -82.4),
    .init(abbr: "GA", region: .southAtlantic, lat: 32.7, lon: -83.4),
    .init(abbr: "MD", region: .southAtlantic, lat: 39.0, lon: -76.8),
    .init(abbr: "NC", region: .southAtlantic, lat: 35.5, lon: -79.4),
    .init(abbr: "SC", region: .southAtlantic, lat: 33.9, lon: -80.9),
    .init(abbr: "VA", region: .southAtlantic, lat: 37.5, lon: -78.8),
    .init(abbr: "WV", region: .southAtlantic, lat: 38.6, lon: -80.6),
    .init(abbr: "AL", region: .eastSouthCentral, lat: 32.8, lon: -86.8),
    .init(abbr: "KY", region: .eastSouthCentral, lat: 37.5, lon: -85.3),
    .init(abbr: "MS", region: .eastSouthCentral, lat: 32.7, lon: -89.7),
    .init(abbr: "TN", region: .eastSouthCentral, lat: 35.8, lon: -86.4),
    .init(abbr: "AR", region: .westSouthCentral, lat: 34.9, lon: -92.4),
    .init(abbr: "LA", region: .westSouthCentral, lat: 31.1, lon: -92.0),
    .init(abbr: "OK", region: .westSouthCentral, lat: 35.6, lon: -97.5),
    .init(abbr: "TX", region: .westSouthCentral, lat: 31.1, lon: -99.3),
    .init(abbr: "AZ", region: .mountain, lat: 34.3, lon: -111.7),
    .init(abbr: "CO", region: .mountain, lat: 39.0, lon: -105.5),
    .init(abbr: "ID", region: .mountain, lat: 44.4, lon: -114.6),
    .init(abbr: "MT", region: .mountain, lat: 47.0, lon: -109.6),
    .init(abbr: "NV", region: .mountain, lat: 39.3, lon: -116.6),
    .init(abbr: "NM", region: .mountain, lat: 34.4, lon: -106.1),
    .init(abbr: "UT", region: .mountain, lat: 39.3, lon: -111.7),
    .init(abbr: "WY", region: .mountain, lat: 43.0, lon: -107.6),
    .init(abbr: "CA", region: .pacific, lat: 37.2, lon: -119.5),
    .init(abbr: "OR", region: .pacific, lat: 43.9, lon: -120.6),
    .init(abbr: "WA", region: .pacific, lat: 47.4, lon: -120.5),
    .init(abbr: "AK", region: .pacific, lat: 64.0, lon: -152.0),
    .init(abbr: "HI", region: .pacific, lat: 20.8, lon: -156.3),
]
