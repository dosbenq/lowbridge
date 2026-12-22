import Compression
import Foundation

/// WW-2: a small PMTiles v3 reader (https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md). MapLibre can read a
/// remote PMTiles file itself, but then it keeps no tiles on disk, cannot serve a saved area first and holds the directories
/// in memory for the life of the process. The app asks for ordinary z/x/y tiles instead (a URLProtocol in the app target) and
/// this reader finds them: header, root directory, leaf directories, then the tile bytes. No networking here: bytes come from
/// a `ByteSource` (a local file, or HTTP range requests in the app).

public enum PMTilesError: Error, Equatable {
    case notPMTiles, unsupportedVersion(Int), corrupt(String), unsupportedCompression(UInt8)
}

public struct PMTilesHeader: Equatable, Sendable {
    public static let size = 127
    public var rootOffset, rootLength, metadataOffset, metadataLength, leafOffset, leafLength, dataOffset, dataLength: UInt64
    public var addressedTiles, tileEntries, tileContents: UInt64
    public var clustered: Bool
    /// 1 none, 2 gzip.
    public var internalCompression, tileCompression: UInt8
    public var minZoom, maxZoom: UInt8
    /// Degrees, from the header's 1e-7 integers.
    public var minLon, minLat, maxLon, maxLat: Double

    public init(_ d: Data) throws {
        guard d.count >= Self.size else { throw PMTilesError.corrupt("header is \(d.count) bytes") }
        let b = [UInt8](d.prefix(Self.size))
        guard Array(b[0..<7]) == Array("PMTiles".utf8) else { throw PMTilesError.notPMTiles }
        guard b[7] == 3 else { throw PMTilesError.unsupportedVersion(Int(b[7])) }
        func u64(_ o: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(b[o + $1]) << (8 * UInt64($1)) } }
        func i32(_ o: Int) -> Double { Double(Int32(bitPattern: UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24)) / 1e7 }
        rootOffset = u64(8); rootLength = u64(16); metadataOffset = u64(24); metadataLength = u64(32)
        leafOffset = u64(40); leafLength = u64(48); dataOffset = u64(56); dataLength = u64(64)
        addressedTiles = u64(72); tileEntries = u64(80); tileContents = u64(88)
        clustered = b[96] == 1; internalCompression = b[97]; tileCompression = b[98]
        minZoom = b[100]; maxZoom = b[101]
        minLon = i32(102); minLat = i32(106); maxLon = i32(110); maxLat = i32(114)
    }

    /// Whether the tile's area lies inside the file's bounds at all (a quick no, before any directory is read).
    public func mayContain(z: Int, x: Int, y: Int) -> Bool {
        guard z >= Int(minZoom), z <= Int(maxZoom) else { return false }
        let n = Double(1 << z)
        let west = Double(x) / n * 360 - 180, east = Double(x + 1) / n * 360 - 180
        func lat(_ y: Double) -> Double { atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi }
        let north = lat(Double(y)), south = lat(Double(y + 1))
        return east > minLon && west < maxLon && north > minLat && south < maxLat
    }
}

public struct PMTilesEntry: Equatable, Sendable {
    public var tileID: UInt64
    public var offset: UInt64
    public var length: UInt32
    /// 0 marks a pointer to a leaf directory.
    public var runLength: UInt32
    public var isLeaf: Bool { runLength == 0 }
}

public enum PMTiles {
    /// The Hilbert-curve id of a tile: tiles of lower zooms first, then along the curve within a zoom.
    public static func tileID(z: Int, x: Int, y: Int) -> UInt64 {
        var acc: UInt64 = 0
        for i in 0..<z { acc += UInt64(1) << (2 * UInt64(i)) }
        let n = 1 << z
        var (tx, ty) = (x, y), d: UInt64 = 0, s = n >> 1
        while s > 0 {
            let rx = (tx & s) > 0 ? 1 : 0, ry = (ty & s) > 0 ? 1 : 0
            d += UInt64(s) * UInt64(s) * UInt64((3 * rx) ^ ry)
            if ry == 0 {
                if rx == 1 { tx = s - 1 - tx; ty = s - 1 - ty }
                swap(&tx, &ty)
            }
            s >>= 1
        }
        return acc + d
    }

    /// A directory, already decompressed: entry count, then the four columns (id deltas, run lengths, lengths, offsets).
    public static func parseDirectory(_ data: Data) throws -> [PMTilesEntry] {
        var pos = 0
        let bytes = [UInt8](data)
        func varint() throws -> UInt64 {
            var v: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard pos < bytes.count, shift < 64 else { throw PMTilesError.corrupt("varint") }
                let b = bytes[pos]; pos += 1
                v |= UInt64(b & 0x7f) << shift
                if b < 0x80 { return v }
                shift += 7
            }
        }
        let n = Int(try varint())
        guard n >= 0, n <= bytes.count else { throw PMTilesError.corrupt("entry count \(n)") }
        var e = [PMTilesEntry](repeating: PMTilesEntry(tileID: 0, offset: 0, length: 0, runLength: 0), count: n)
        var last: UInt64 = 0
        for i in 0..<n { last += try varint(); e[i].tileID = last }
        for i in 0..<n { e[i].runLength = UInt32(truncatingIfNeeded: try varint()) }
        for i in 0..<n { e[i].length = UInt32(truncatingIfNeeded: try varint()) }
        for i in 0..<n {
            let v = try varint()
            e[i].offset = v == 0 && i > 0 ? e[i - 1].offset + UInt64(e[i - 1].length) : v &- 1
        }
        return e
    }

    /// The entry that holds `id`: a tile entry whose run covers it, or the leaf-directory pointer to follow; nil if absent.
    public static func find(_ entries: [PMTilesEntry], _ id: UInt64) -> PMTilesEntry? {
        var lo = 0, hi = entries.count - 1
        while lo <= hi {
            let m = (lo + hi) >> 1
            if id > entries[m].tileID { lo = m + 1 } else if id < entries[m].tileID { hi = m - 1 } else { return entries[m] }
        }
        // `hi` is the last entry with a smaller id.
        guard hi >= 0 else { return nil }
        let e = entries[hi]
        if e.isLeaf { return e }
        return id - e.tileID < UInt64(e.runLength) ? e : nil
    }

    /// gzip to plain bytes (directories are gzip inside the file; tiles are passed on still compressed).
    public static func gunzip(_ d: Data) throws -> Data {
        let b = [UInt8](d)
        guard b.count >= 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { throw PMTilesError.corrupt("not gzip") }
        var p = 10
        let flags = b[3]
        if flags & 4 != 0 { guard p + 2 <= b.count else { throw PMTilesError.corrupt("gzip") }; p += 2 + (Int(b[p]) | Int(b[p + 1]) << 8) }
        for bit: UInt8 in [8, 16] where flags & bit != 0 {
            while p < b.count, b[p] != 0 { p += 1 }
            p += 1
        }
        if flags & 2 != 0 { p += 2 }
        guard p < b.count - 8 else { throw PMTilesError.corrupt("gzip body") }
        let n = b.count
        let isize = Int(b[n - 4]) | Int(b[n - 3]) << 8 | Int(b[n - 2]) << 16 | Int(b[n - 1]) << 24
        let capacity = max(isize, 64)
        guard capacity <= 256 << 20 else { throw PMTilesError.corrupt("gzip size \(isize)") }
        var out = [UInt8](repeating: 0, count: capacity)
        let written = b.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                compression_decode_buffer(dst.baseAddress!, capacity, src.baseAddress! + p, n - 8 - p, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 || isize == 0 else { throw PMTilesError.corrupt("inflate") }
        return Data(out.prefix(written))
    }

    public static func decompress(_ d: Data, _ kind: UInt8) throws -> Data {
        switch kind {
        case 1: return d
        case 2: return try gunzip(d)
        default: throw PMTilesError.unsupportedCompression(kind)
        }
    }
}

/// Where a reader gets bytes: a local file, or HTTP range requests.
public protocol ByteSource: Sendable {
    func read(offset: UInt64, length: Int) async throws -> Data
}

/// A local file, opened for the duration of one read only, so nothing keeps a saved area's file open across a region
/// replacement (#133).
public struct FileByteSource: ByteSource {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func read(offset: UInt64, length: Int) async throws -> Data {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        try h.seek(toOffset: offset)
        return try h.read(upToCount: length) ?? Data()
    }
}

/// Finds tiles in one PMTiles file. Directories are cached in memory (the leaf ones up to `leafCache`); to keep them
/// across launches, wrap the source so that its reads are cached on disk (the app does).
public actor PMTilesReader {
    public let source: ByteSource
    private var header: PMTilesHeader?
    private var root: [PMTilesEntry]?
    private var leaves: [UInt64: [PMTilesEntry]] = [:]
    private var leafOrder: [UInt64] = []
    private let leafCache: Int
    private let dirCache: TileDiskCache?, dirPrefix: String

    /// `directoryCache` (with `cachePrefix`, the data version) keeps the first 16 KB (header and root directory) and every leaf
    /// directory on disk, so a warm start can find tiles with no network at all.
    public init(source: ByteSource, leafCache: Int = 128, directoryCache: TileDiskCache? = nil, cachePrefix: String = "") {
        self.source = source; self.leafCache = leafCache; dirCache = directoryCache; dirPrefix = cachePrefix
    }

    private func readDirectory(offset: UInt64, length: Int) async throws -> Data {
        let key = "\(dirPrefix)/d/\(offset)-\(length)"
        if let c = dirCache, let d = c.get(key) { return d }
        let d = try await source.read(offset: offset, length: length)
        if let c = dirCache, d.count == length || offset == 0 { c.put(key, d) }
        return d
    }

    public func header() async throws -> PMTilesHeader {
        try await load().0
    }

    private func load() async throws -> (PMTilesHeader, [PMTilesEntry]) {
        if let h = header, let r = root { return (h, r) }
        // The spec's first read: the header and the root directory together are within the first 16,384 bytes.
        let first = try await readDirectory(offset: 0, length: 16384)
        let h = try PMTilesHeader(first)
        let rootEnd = Int(h.rootOffset + h.rootLength)
        let rootBytes = rootEnd <= first.count ? first.subdata(in: Int(h.rootOffset)..<rootEnd)
            : try await source.read(offset: h.rootOffset, length: Int(h.rootLength))
        let r = try PMTiles.parseDirectory(PMTiles.decompress(rootBytes, h.internalCompression))
        header = h; root = r
        return (h, r)
    }

    /// Whether the file is authoritative for this tile: its area and zoom range include the tile (a saved area answers
    /// for everything inside its bounds, even tiles it has no data for).
    public func covers(z: Int, x: Int, y: Int) async throws -> Bool {
        try await load().0.mayContain(z: z, x: x, y: y)
    }

    /// The tile's bytes exactly as stored (gzip for Protomaps files), or nil if the file has no such tile.
    public func tile(z: Int, x: Int, y: Int) async throws -> Data? {
        let (h, r) = try await load()
        guard h.mayContain(z: z, x: x, y: y) else { return nil }
        let id = PMTiles.tileID(z: z, x: x, y: y)
        var entries = r
        for _ in 0..<4 {
            guard let e = PMTiles.find(entries, id) else { return nil }
            if !e.isLeaf {
                return try await source.read(offset: h.dataOffset + e.offset, length: Int(e.length))
            }
            entries = try await leaf(h, e)
        }
        throw PMTilesError.corrupt("directories nest too deep")
    }

    /// The stored length of the tile (0 when the file has none there), from the directories only: no tile bytes are read.
    public func tileLength(z: Int, x: Int, y: Int) async throws -> Int {
        let (h, r) = try await load()
        guard h.mayContain(z: z, x: x, y: y) else { return 0 }
        let id = PMTiles.tileID(z: z, x: x, y: y)
        var entries = r
        for _ in 0..<4 {
            guard let e = PMTiles.find(entries, id) else { return 0 }
            if !e.isLeaf { return Int(e.length) }
            entries = try await leaf(h, e)
        }
        throw PMTilesError.corrupt("directories nest too deep")
    }

    private func leaf(_ h: PMTilesHeader, _ e: PMTilesEntry) async throws -> [PMTilesEntry] {
        if let l = leaves[e.offset] {
            if let i = leafOrder.firstIndex(of: e.offset) { leafOrder.remove(at: i); leafOrder.append(e.offset) }
            return l
        }
        let raw = try await readDirectory(offset: h.leafOffset + e.offset, length: Int(e.length))
        let l = try PMTiles.parseDirectory(PMTiles.decompress(raw, h.internalCompression))
        leaves[e.offset] = l; leafOrder.append(e.offset)
        if leafOrder.count > leafCache { leaves[leafOrder.removeFirst()] = nil }
        return l
    }
}
