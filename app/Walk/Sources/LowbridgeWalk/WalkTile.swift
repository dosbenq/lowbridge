import Foundation

/// A point on the ground. (The app converts from and to CoreLocation; this package also builds on Linux.)
public struct WalkPoint: Equatable, Sendable {
    public var lat: Double, lon: Double
    public init(lat: Double, lon: Double) { self.lat = lat; self.lon = lon }
}

/// Way kinds (docs/interfaces/walk.md). Raw values are what the tiles store.
public enum WayKind: UInt8, Sendable {
    case footway, sidewalk, crossing, path, steps, pedestrian, cycleway, track
    case livingStreet, residential, service, unclassified, tertiary, secondary, primary, trunk

    /// A street shared with cars, as opposed to a way made for walking.
    public var isStreet: Bool { rawValue >= WayKind.livingStreet.rawValue }
    /// A street busy enough that walking along it without a sidewalk, or crossing it unaided, needs saying.
    public var isMajor: Bool { rawValue >= WayKind.tertiary.rawValue }
}

public enum SidewalkTag: Sendable { case unknown, yes, no, separate }

public struct WayBits: OptionSet, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public static let unpaved = WayBits(rawValue: 1 << 2), lit = WayBits(rawValue: 1 << 3), unlit = WayBits(rawValue: 1 << 4)
    public static let bridge = WayBits(rawValue: 1 << 5), tunnel = WayBits(rawValue: 1 << 6)
    public static let marked = WayBits(rawValue: 1 << 7), signals = WayBits(rawValue: 1 << 8), minor = WayBits(rawValue: 1 << 9)
    public var sidewalk: SidewalkTag {
        switch rawValue & 3 {
        case 1: return .yes
        case 2: return .no
        case 3: return .separate
        default: return .unknown
        }
    }
}

public struct NodeBits: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let crossing = NodeBits(rawValue: 1), signals = NodeBits(rawValue: 2), marked = NodeBits(rawValue: 4)
    public static let unmarked = NodeBits(rawValue: 8), stopSign = NodeBits(rawValue: 16), blocked = NodeBits(rawValue: 32)
}

public enum WalkTileError: Error, Equatable { case notAWalkTile, unsupportedVersion(Int), corrupt }

/// One decoded zoom-12 tile.
public struct WalkTile: Sendable {
    public static let zoom = 12

    public struct Way: Sendable {
        public var id: Int64
        public var kind: WayKind
        public var bits: WayBits
        public var name: String
        public var nodes: [Int32]  // indices into the tile's node arrays
    }

    public var nodeIDs: [Int64] = []
    public var lat: [Int32] = [], lon: [Int32] = []  // degrees x 1e6
    public var nodeBits: [NodeBits] = []
    public var ways: [Way] = []

    public init(_ data: Data) throws {
        var r = Reader(bytes: [UInt8](data))
        guard r.bytes.count >= 5, Array(r.bytes[0..<4]) == Array("LBWK".utf8) else { throw WalkTileError.notAWalkTile }
        guard r.bytes[4] == 1 else { throw WalkTileError.unsupportedVersion(Int(r.bytes[4])) }
        r.at = 5
        let lengths = try r.list(try r.count())
        let strings = try lengths.map { n -> String in String(decoding: try r.take(Int(n)), as: UTF8.self) }
        let nn = try r.count()
        nodeIDs = try r.running(nn)
        lat = try r.running(nn).map { Int32(truncatingIfNeeded: $0) }
        lon = try r.running(nn).map { Int32(truncatingIfNeeded: $0) }
        nodeBits = try r.take(nn).map { NodeBits(rawValue: $0) }
        let nw = try r.count()
        let ids = try r.running(nw)
        let kinds = try r.take(nw)
        let bits = try r.list(nw), names = try r.list(nw), lens = try r.list(nw)
        var total = 0
        for n in lens {
            guard n >= 2, n <= UInt64(r.bytes.count) else { throw WalkTileError.corrupt }
            total += Int(n)
        }
        let refs = try r.running(total)
        var at = 0
        ways.reserveCapacity(nw)
        for i in 0..<nw {
            let n = Int(lens[i])
            guard names[i] < UInt64(strings.count), let kind = WayKind(rawValue: kinds[kinds.startIndex + i]) else { throw WalkTileError.corrupt }
            let nodes = try refs[at..<at + n].map { v -> Int32 in
                guard v >= 0, v < Int64(nn) else { throw WalkTileError.corrupt }
                return Int32(v)
            }
            at += n
            ways.append(Way(id: ids[i], kind: kind, bits: WayBits(rawValue: UInt16(truncatingIfNeeded: bits[i])), name: strings[Int(names[i])], nodes: nodes))
        }
    }

    /// The zoom-12 tile that holds `p`.
    public static func tile(of p: WalkPoint) -> TileID {
        let n = Double(1 << zoom), rad = p.lat * .pi / 180
        let x = Int((p.lon + 180) / 360 * n), y = Int((1 - asinh(tan(rad)) / .pi) / 2 * n)
        return TileID(x: min(max(x, 0), Int(n) - 1), y: min(max(y, 0), Int(n) - 1))
    }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        mutating func varint() throws -> UInt64 {
            var v: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard at < bytes.count, shift < 64 else { throw WalkTileError.corrupt }
                let b = bytes[at]
                at += 1
                v |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return v }
                shift += 7
            }
        }
        /// A count of things that each take at least one byte, so a damaged file cannot ask for gigabytes.
        mutating func count() throws -> Int {
            let v = try varint()
            guard v <= UInt64(bytes.count) else { throw WalkTileError.corrupt }
            return Int(v)
        }
        mutating func list(_ n: Int) throws -> [UInt64] {
            var out = [UInt64]()
            out.reserveCapacity(n)
            for _ in 0..<n { out.append(try varint()) }
            return out
        }
        /// `n` zigzag differences, summed.
        mutating func running(_ n: Int) throws -> [Int64] {
            guard n <= bytes.count - at else { throw WalkTileError.corrupt }
            var out = [Int64](), sum: Int64 = 0
            out.reserveCapacity(n)
            for _ in 0..<n {
                let z = try varint()
                sum &+= Int64(bitPattern: z >> 1) ^ -Int64(z & 1)
                out.append(sum)
            }
            return out
        }
        mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n >= 0, n <= bytes.count - at else { throw WalkTileError.corrupt }
            defer { at += n }
            return bytes[at..<at + n]
        }
    }
}

public struct TileID: Hashable, Sendable {
    public var x: Int, y: Int
    public init(x: Int, y: Int) { self.x = x; self.y = y }
}
