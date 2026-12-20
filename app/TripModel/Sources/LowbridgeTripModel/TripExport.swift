import Foundation

/// Writes a trip as one shareable `<slug>.lowbridgetrip` file: the same `lowbridge.trip.v1` JSON as the store,
/// pretty-printed for people who open it in a text editor.
public enum TripExport {
    /// File extension for shared trips (see docs/interfaces/trip.md, "Sharing a trip as a file").
    public static let fileExtension = "lowbridgetrip"

    /// Longest slug, in characters, before the `.lowbridgetrip` extension.
    public static let maxSlugLength = 60

    /// Validates, then returns pretty-printed JSON. Same content and rounding as `Trip.encoded()`; only the whitespace differs.
    public static func data(for trip: Trip) throws -> Data {
        try trip.validate()
        var t = trip
        func r(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }
        t.days = trip.days.map { day in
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
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(timestampFormatter.string(from: date))
        }
        return try e.encode(t)
    }

    /// Writes `<slug>.lowbridgetrip` into `directory` and returns its URL.
    ///
    /// The name comes from `slug(from: trip.name)`. If that name is taken, the next free one is used:
    /// `coast-2.lowbridgetrip`, `coast-3.lowbridgetrip`, and so on. An existing file is never replaced.
    /// The bytes go to a temporary file in the same folder first and are moved into place, so a reader
    /// never sees a partly written share file.
    @discardableResult
    public static func write(_ trip: Trip, toDirectory directory: URL) throws -> URL {
        let data = try data(for: trip)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let base = slug(from: trip.name)
        let temp = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: temp, options: .atomic)
        do {
            var n = 1
            while true {
                let name = n == 1 ? base : "\(base)-\(n)"
                let target = directory.appendingPathComponent("\(name).\(fileExtension)")
                if !fm.fileExists(atPath: target.path) {
                    do {
                        try fm.moveItem(at: temp, to: target)
                        return target
                    } catch {
                        // Another writer took the name between the check and the move: try the next one.
                        if !fm.fileExists(atPath: target.path) { throw error }
                    }
                }
                n += 1
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    /// A file-name slug for a trip name: lowercase ASCII letters and digits, runs of anything else become one `-`,
    /// no leading or trailing `-`, at most `maxSlugLength` characters. Accents fold to their base letter
    /// (`Ñandú` becomes `nandu`). A name with nothing usable gives `trip`.
    public static func slug(from name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var out = ""
        var pendingDash = false
        for scalar in folded.unicodeScalars {
            let v = scalar.value
            let isLetter = (v >= 97 && v <= 122) || (v >= 65 && v <= 90)
            let isDigit = v >= 48 && v <= 57
            if isLetter || isDigit {
                if pendingDash && !out.isEmpty { out.append("-") }
                pendingDash = false
                out.append(Character(UnicodeScalar(v | (isLetter ? 0x20 : 0))!))
            } else {
                pendingDash = true
            }
        }
        if out.count > maxSlugLength {
            out = String(out.prefix(maxSlugLength))
            while out.hasSuffix("-") { out.removeLast() }
        }
        return out.isEmpty ? "trip" : out
    }

    static let timestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()
}
