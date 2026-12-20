import Foundation

public enum SketchError: Error, Equatable {
    case wrongSchema(String)
    case tooFewPoints(Int)
    case badCoordinate(index: Int)
}

/// The PL-1 sketch file: `{"schema":"lowbridge.sketch.v1","name":"...","points":[[lat,lon],...]}`.
/// WGS84, in drawing order, at least 2 points. PL-2 reads this.
public struct SketchFile: Equatable, Sendable, Codable {
    public static let schemaV1 = "lowbridge.sketch.v1"

    public var schema: String
    public var name: String
    public var points: [SketchPoint]

    public init(name: String, points: [SketchPoint]) {
        self.schema = Self.schemaV1
        self.name = name
        self.points = points
    }

    /// Throws unless this is a well-formed v1 sketch.
    public func validate() throws {
        guard schema == Self.schemaV1 else { throw SketchError.wrongSchema(schema) }
        guard points.count >= 2 else { throw SketchError.tooFewPoints(points.count) }
        for (i, p) in points.enumerated() where !(p.lat.isFinite && p.lon.isFinite && abs(p.lat) <= 90 && abs(p.lon) <= 180) {
            throw SketchError.badCoordinate(index: i)
        }
    }

    /// Validates, rounds coordinates to 6 decimals (about 0.1 m) and encodes with sorted keys.
    public func encoded() throws -> Data {
        try validate()
        var rounded = self
        rounded.points = points.map { SketchPoint(lat: Self.round6($0.lat), lon: Self.round6($0.lon)) }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(rounded)
    }

    public static func decode(_ data: Data) throws -> SketchFile {
        let f = try JSONDecoder().decode(SketchFile.self, from: data)
        try f.validate()
        return f
    }

    /// Writes the file atomically, creating the folder if needed.
    public func write(to url: URL) throws {
        let data = try encoded()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public static func read(from url: URL) throws -> SketchFile { try decode(Data(contentsOf: url)) }

    /// A file-name-safe version of a sketch name ("Sunday loop!" becomes "sunday-loop"); "sketch" when nothing is left.
    public static func fileName(for name: String) -> String {
        let slug = name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let joined = String(slug).split(separator: "-").joined(separator: "-")
        return (joined.isEmpty ? "sketch" : String(joined.prefix(60))) + ".json"
    }

    private static func round6(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }
}
