import Foundation

/// What the map marks about one street's parking: a byte per OpenStreetMap way, from its `parking:left/right/both` tags
/// (and the older `parking:lane`), built by `scripts/parking/curbs.py` (docs/interfaces/parking.md).
public struct CurbTags: Equatable, Sendable {
    public enum Side: UInt8, Sendable { case unknown, parking, none }

    public let byte: UInt8
    public init(byte: UInt8) { self.byte = byte }

    public var left: Side { Side(rawValue: byte & 3) ?? .unknown }
    public var right: Side { Side(rawValue: (byte >> 2) & 3) ?? .unknown }
    public var paid: Bool { byte & 16 != 0 }
    public var timeLimit: Bool { byte & 32 != 0 }
    public var permit: Bool { byte & 64 != 0 }
    public var someTimes: Bool { byte & 128 != 0 }
}

/// Way id to `CurbTags`, held as two sorted arrays.
public struct CurbTable: Sendable {
    private var ids: [Int64] = []
    private var bytes: [UInt8] = []

    public enum Failure: Error { case notACurbTable, corrupt }

    public init() {}

    /// `"LBPK"`, a version byte (1), a count, then per way the difference from the id before (unsigned LEB128) and the tag byte.
    public init(_ data: Data) throws {
        let d = [UInt8](data)
        guard d.count >= 5, Array(d[0..<4]) == Array("LBPK".utf8), d[4] == 1 else { throw Failure.notACurbTable }
        var at = 5
        func varint() throws -> UInt64 {
            var v: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard at < d.count, shift < 63 else { throw Failure.corrupt }
                let b = d[at]
                at += 1
                v |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return v }
                shift += 7
            }
        }
        let count = try varint()
        guard count <= UInt64(d.count) / 2 else { throw Failure.corrupt }
        ids.reserveCapacity(Int(count)); bytes.reserveCapacity(Int(count))
        var id: Int64 = 0
        for _ in 0..<count {
            let step = try varint()
            guard step > 0, step <= UInt64(Int64.max - id), at < d.count else { throw Failure.corrupt }
            id += Int64(step)
            ids.append(id); bytes.append(d[at])
            at += 1
        }
    }

    public var count: Int { ids.count }

    public subscript(way: Int64) -> CurbTags? { byte(way).map(CurbTags.init(byte:)) }

    /// The byte stored under a key, whatever it stands for (`LotTable` keeps the same file format).
    func byte(_ key: Int64) -> UInt8? {
        var lo = 0, hi = ids.count
        while lo < hi {
            let m = (lo + hi) / 2
            if ids[m] < key { lo = m + 1 } else { hi = m }
        }
        return lo < ids.count && ids[lo] == key ? bytes[lo] : nil
    }

    /// The table shipped with the app: US streets, from OpenStreetMap (ODbL). Read once, when first asked.
    public static let bundled = load("curbs")

    static func load(_ name: String) -> CurbTable {
        guard let url = Bundle.module.url(forResource: name, withExtension: "bin"),
              let data = try? Data(contentsOf: url), let table = try? CurbTable(data) else { return CurbTable() }
        return table
    }
}

/// What the map says about a car park: its kind, whether it charges and who may use it, from `scripts/parking/lots.py`.
public struct LotInfo: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case garage, underground, unsaid }
    public enum Access: Equatable, Sendable { case unsaid, customers, restricted }

    public let byte: UInt8
    public init(byte: UInt8) { self.byte = byte }

    public var kind: Kind { byte & 1 != 0 ? .garage : byte & 2 != 0 ? .underground : .unsaid }
    public var paid: Bool { byte & 4 != 0 }
    public var access: Access { byte & 16 != 0 ? .restricted : byte & 8 != 0 ? .customers : .unsaid }
}

/// Car park to `LotInfo`, keyed by the OpenStreetMap element ("n12", "w34") that search results carry.
public struct LotTable: Sendable {
    let table: CurbTable
    public init(_ table: CurbTable) { self.table = table }
    public static let bundled = LotTable(CurbTable.load("lots"))

    public subscript(osm: String) -> LotInfo? {
        guard let first = osm.first, let type = "nwr".firstIndex(of: first), let id = Int64(osm.dropFirst()), id > 0, id < Int64.max / 4 else { return nil }
        return table.byte(id * 4 + Int64("nwr".distance(from: "nwr".startIndex, to: type))).map(LotInfo.init(byte:))
    }
}
