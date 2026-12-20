import Foundation

/// A WGS84 point. Encoded as a `[lat, lon]` pair (the `lowbridge.sketch.v1` points convention).
public struct TripPoint: Equatable, Sendable, Codable {
    public var lat: Double
    public var lon: Double

    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        lat = try c.decode(Double.self)
        lon = try c.decode(Double.self)
        if !c.isAtEnd {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "a point is exactly [lat, lon]")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(lat)
        try c.encode(lon)
    }

    var isValid: Bool { lat.isFinite && lon.isFinite && abs(lat) <= 90 && abs(lon) <= 180 }
}

public enum FuelType: String, Equatable, Sendable, Codable {
    case gasoline, diesel, electric, hybrid, other
}

/// Fuel economy of the group's vehicle: litres per 100 km, or miles per US gallon.
public enum FuelEconomy: Equatable, Sendable, Codable {
    case litresPer100km(Double)
    case mpg(Double)

    private enum CodingKeys: String, CodingKey { case unit, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let value = try c.decode(Double.self, forKey: .value)
        switch try c.decode(String.self, forKey: .unit) {
        case "l_per_100km": self = .litresPer100km(value)
        case "mpg": self = .mpg(value)
        case let u:
            throw DecodingError.dataCorruptedError(forKey: .unit, in: c, debugDescription: "unknown fuel economy unit \(u)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .litresPer100km(let v): try c.encode("l_per_100km", forKey: .unit); try c.encode(v, forKey: .value)
        case .mpg(let v): try c.encode("mpg", forKey: .unit); try c.encode(v, forKey: .value)
        }
    }

    public var value: Double {
        switch self {
        case .litresPer100km(let v), .mpg(let v): return v
        }
    }

    /// Litres per 100 km, whichever unit it was entered in (US gallon).
    public var litresPer100km: Double {
        switch self {
        case .litresPer100km(let v): return v
        case .mpg(let v): return 235.214583 / v
        }
    }
}

public struct Vehicle: Equatable, Sendable, Codable {
    public var fuelEconomy: FuelEconomy
    public var fuelType: FuelType

    public init(fuelEconomy: FuelEconomy, fuelType: FuelType) {
        self.fuelEconomy = fuelEconomy
        self.fuelType = fuelType
    }

    enum CodingKeys: String, CodingKey { case fuelEconomy = "fuel_economy", fuelType = "fuel_type" }
}

public struct Traveller: Equatable, Sendable, Codable {
    public var id: String
    public var name: String
    /// Relative share of shared costs (1 = one full share, 0.5 = half). Finite and > 0.
    public var shareWeight: Double

    public init(id: String = UUID().uuidString, name: String, shareWeight: Double = 1) {
        self.id = id
        self.name = name
        self.shareWeight = shareWeight
    }

    enum CodingKeys: String, CodingKey { case id, name, shareWeight = "share_weight" }
}

public struct Group: Equatable, Sendable, Codable {
    public var travellers: [Traveller]
    public var vehicle: Vehicle?

    public init(travellers: [Traveller] = [], vehicle: Vehicle? = nil) {
        self.travellers = travellers
        self.vehicle = vehicle
    }
}

public enum StopKind: String, Equatable, Sendable, Codable {
    case start, waypoint, overnight, end
}

public struct Stop: Equatable, Sendable, Codable {
    public var id: String
    public var name: String
    public var lat: Double
    public var lon: Double
    public var kind: StopKind
    /// Nights stayed here; for `overnight` stops (>= 0 when set).
    public var stayNights: Int?

    public init(id: String = UUID().uuidString, name: String, lat: Double, lon: Double, kind: StopKind, stayNights: Int? = nil) {
        self.id = id
        self.name = name
        self.lat = lat
        self.lon = lon
        self.kind = kind
        self.stayNights = stayNights
    }

    enum CodingKeys: String, CodingKey { case id, name, lat, lon, kind, stayNights = "stay_nights" }
}

public struct Leg: Equatable, Sendable, Codable {
    public var from: Stop
    public var to: Stop
    /// `[lat, lon]` pairs, WGS84, in driving order.
    public var polyline: [TripPoint]
    public var distanceM: Double
    public var durationS: Double

    public init(from: Stop, to: Stop, polyline: [TripPoint], distanceM: Double, durationS: Double) {
        self.from = from
        self.to = to
        self.polyline = polyline
        self.distanceM = distanceM
        self.durationS = durationS
    }

    /// A leg from any polyline of `[lat, lon]` pairs (a route, a sketch's points, a snapped path).
    public init(from: Stop, to: Stop, polyline: [(lat: Double, lon: Double)], distanceM: Double, durationS: Double) {
        self.init(from: from, to: to, polyline: polyline.map { TripPoint(lat: $0.lat, lon: $0.lon) }, distanceM: distanceM, durationS: durationS)
    }

    /// A leg from a route's GeoJSON `geometry.coordinates` (`[lon, lat]` pairs, route.md); flips them to `[lat, lon]`.
    public init(from: Stop, to: Stop, geoJSONCoordinates: [[Double]], distanceM: Double, durationS: Double) throws {
        var pts: [TripPoint] = []
        for (i, c) in geoJSONCoordinates.enumerated() {
            guard c.count >= 2 else { throw TripError.badCoordinate(path: "polyline[\(i)]") }
            pts.append(TripPoint(lat: c[1], lon: c[0]))
        }
        self.init(from: from, to: to, polyline: pts, distanceM: distanceM, durationS: durationS)
    }

    enum CodingKeys: String, CodingKey { case from, to, polyline, distanceM = "distance_m", durationS = "duration_s" }
}

public struct Day: Equatable, Sendable, Codable {
    /// 0-based position in the trip.
    public var index: Int
    /// `YYYY-MM-DD`, when the trip has dates.
    public var date: String?
    public var legs: [Leg]

    public init(index: Int, date: String? = nil, legs: [Leg]) {
        self.index = index
        self.date = date
        self.legs = legs
    }
}

public struct Trip: Equatable, Sendable, Codable {
    public static let schemaV1 = "lowbridge.trip.v1"
    public static let currentVersion = 1

    public var schema: String
    public var version: Int
    public var id: String
    public var name: String
    public var created: Date
    public var updated: Date
    /// `YYYY-MM-DD`.
    public var startDate: String?
    public var group: Group
    public var days: [Day]

    public init(id: String = UUID().uuidString, name: String, created: Date = Date(), updated: Date? = nil,
                startDate: String? = nil, group: Group = Group(), days: [Day]) {
        self.schema = Self.schemaV1
        self.version = Self.currentVersion
        self.id = id
        self.name = name
        self.created = created
        self.updated = updated ?? created
        self.startDate = startDate
        self.group = group
        self.days = days
    }

    enum CodingKeys: String, CodingKey { case schema, version, id, name, created, updated, startDate = "start_date", group, days }
}
