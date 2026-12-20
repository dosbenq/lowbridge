import Foundation

public enum TripError: Error, Equatable {
    case wrongSchema(String)
    case unsupportedVersion(Int)
    case badID(String)
    case emptyDays
    case badDayIndex(position: Int, index: Int)
    case emptyLegs(day: Int)
    case badCoordinate(path: String)
    case tooFewPoints(path: String, count: Int)
    case badNumber(path: String)
    case badDate(path: String)
}

extension Trip {
    /// Throws unless this is a well-formed v1 trip.
    public func validate() throws {
        guard schema == Self.schemaV1 else { throw TripError.wrongSchema(schema) }
        guard version == Self.currentVersion else { throw TripError.unsupportedVersion(version) }
        guard Self.isSafeID(id) else { throw TripError.badID(id) }
        if let s = startDate, !Self.isDate(s) { throw TripError.badDate(path: "start_date") }
        for (i, t) in group.travellers.enumerated() where !(t.shareWeight.isFinite && t.shareWeight > 0) {
            throw TripError.badNumber(path: "group.travellers[\(i)].share_weight")
        }
        if let v = group.vehicle, !(v.fuelEconomy.value.isFinite && v.fuelEconomy.value > 0) {
            throw TripError.badNumber(path: "group.vehicle.fuel_economy")
        }
        guard !days.isEmpty else { throw TripError.emptyDays }
        for (d, day) in days.enumerated() {
            guard day.index == d else { throw TripError.badDayIndex(position: d, index: day.index) }
            if let s = day.date, !Self.isDate(s) { throw TripError.badDate(path: "days[\(d)].date") }
            guard !day.legs.isEmpty else { throw TripError.emptyLegs(day: d) }
            for (l, leg) in day.legs.enumerated() {
                let p = "days[\(d)].legs[\(l)]"
                try Self.check(leg.from, path: p + ".from")
                try Self.check(leg.to, path: p + ".to")
                guard leg.polyline.count >= 2 else { throw TripError.tooFewPoints(path: p + ".polyline", count: leg.polyline.count) }
                for (i, pt) in leg.polyline.enumerated() where !pt.isValid {
                    throw TripError.badCoordinate(path: p + ".polyline[\(i)]")
                }
                guard leg.distanceM.isFinite, leg.distanceM >= 0 else { throw TripError.badNumber(path: p + ".distance_m") }
                guard leg.durationS.isFinite, leg.durationS >= 0 else { throw TripError.badNumber(path: p + ".duration_s") }
            }
        }
    }

    /// Validates, rounds coordinates to 6 decimals and encodes with sorted keys, ISO 8601 UTC timestamps.
    public func encoded() throws -> Data {
        try validate()
        var t = self
        func r(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }
        t.days = days.map { day in
            var day = day
            day.legs = day.legs.map { leg in
                var leg = leg
                leg.polyline = leg.polyline.map { TripPoint(lat: r($0.lat), lon: r($0.lon)) }
                leg.from.lat = r(leg.from.lat); leg.from.lon = r(leg.from.lon)
                leg.to.lat = r(leg.to.lat); leg.to.lon = r(leg.to.lon)
                return leg
            }
            return day
        }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(Self.timestamp.string(from: date))
        }
        return try e.encode(t)
    }

    public static func decode(_ data: Data) throws -> Trip {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = Trip.timestamp.date(from: s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "not an ISO 8601 UTC timestamp: \(s)")
            }
            return date
        }
        let t = try d.decode(Trip.self, from: data)
        try t.validate()
        return t
    }

    private static let timestamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    private static func check(_ s: Stop, path: String) throws {
        guard s.lat.isFinite, s.lon.isFinite, abs(s.lat) <= 90, abs(s.lon) <= 180 else { throw TripError.badCoordinate(path: path) }
        if let n = s.stayNights, n < 0 { throw TripError.badNumber(path: path + ".stay_nights") }
    }

    /// Ids become file names: letters, digits, `-` and `_` only, 1 to 64 characters.
    static func isSafeID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 64 && id.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }
    }

    static func isDate(_ s: String) -> Bool {
        let p = s.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3, p[0].count == 4, p[1].count == 2, p[2].count == 2,
              let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]), (1...12).contains(m), d >= 1 else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: 1)) else { return false }
        return d <= (cal.range(of: .day, in: .month, for: date)?.count ?? 0)
    }
}
