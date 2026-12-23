import CryptoKit
import Foundation

/// NAV-4: the US search shards (docs/interfaces/search.md, "Shards"), read with the same pieces as the map tiles and graph cells: one
/// PMTiles file in the bucket, `PMTilesReader` for the range reads and `TileDiskCache` for what stays on the phone. `manifest.json` next to
/// it lists every shard with the sha256 of its stored and of its unpacked bytes; both are checked before a shard is kept.
///
/// Shards are cached unpacked, because SQLite opens them as files. Use a cache directory of its own, like the graph cells.
public final class ShardArchive: @unchecked Sendable {
    /// A web map tile. The set is a partition: no shard lies inside another, but their zooms differ (8 in the country to 13 downtown).
    public struct Key: Hashable, Sendable, CustomStringConvertible {
        public var z: Int, x: Int, y: Int
        public init(z: Int, x: Int, y: Int) { self.z = z; self.x = x; self.y = y }
        public var description: String { "\(z)/\(x)/\(y)" }
    }

    public struct Shard: Sendable, Equatable {
        public var key: Key, size: Int, rawSize: Int, sha256: String, rawSha256: String
        /// Where the shard is in the file, when the manifest says so (a manifest in the app does): read without the file's directory.
        public var offset: UInt64? = nil
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case badManifest, unknown(Key), missing(Key), wrongBytes(Key), notStored(Key)
        public var description: String {
            switch self {
            case .badManifest: return "the search manifest cannot be read"
            case .unknown(let k): return "there is no search shard \(k)"
            case .missing(let k): return "the file has no search shard \(k)"
            case .wrongBytes(let k): return "search shard \(k) does not match its sha256"
            case .notStored(let k): return "search shard \(k) could not be written to the cache"
            }
        }
    }

    public struct Stats: Sendable, Equatable { public var network = 0, networkBytes = 0 }

    public let version: String
    private let cache: TileDiskCache
    private let source: @Sendable (String) -> ByteSource, file: String
    private let reader: PMTilesReader
    private let lock = NSLock()
    private var shards: [Key: Shard]?
    private var loading: [Key: Task<URL, Error>] = [:]
    private var counted = Stats()
    public var cacheDirectory: URL { cache.directoryURL }
    public var stats: Stats { lock.withLock { counted } }

    /// `source` opens a file of this version by name (`manifest.json`, `search.pmtiles`): HTTPS range reads in the app, files in tests.
    /// `bundled`: this version's manifest from the app, so that it is not fetched.
    public convenience init(version: String, cache: TileDiskCache, bundled: Data? = nil, source: @escaping @Sendable (String) -> ByteSource) {
        self.init(version: version, file: "search.pmtiles", shards: bundled.flatMap { try? Self.parse($0) }, cache: cache, source: source)
    }

    /// One file whose shards are known already (an address source, listed in the manifest of `AddressLayers`).
    init(version: String, file: String, shards: [Key: Shard]?, cache: TileDiskCache, source: @escaping @Sendable (String) -> ByteSource) {
        self.version = version; self.cache = cache; self.source = source; self.file = file; self.shards = shards
        reader = PMTilesReader(source: source(file), directoryCache: cache, cachePrefix: version)
    }

    /// Every shard of the set, from memory, the cache or the source. A version's manifest never changes (a new build is a new version).
    @discardableResult
    public func manifest() async throws -> [Key: Shard] {
        if let s = lock.withLock({ shards }) { return s }
        let key = "\(version)/manifest.json"
        if let d = cache.get(key), let s = try? Self.parse(d) { lock.withLock { shards = s }; return s }
        let d = try await source("manifest.json").read(offset: 0, length: 8 << 20)
        let s = try Self.parse(d)
        cache.put(key, d)
        lock.withLock { shards = s; counted.network += 1; counted.networkBytes += d.count }
        return s
    }

    /// Whether `keys` can answer, and whether `manifest()` will not need the network.
    public var isReady: Bool { lock.withLock { shards != nil } }
    public var manifestIsCached: Bool { cache.url("\(version)/manifest.json") != nil }

    /// The shards within `km` of a point, nearest first. Empty until the manifest has been read.
    public func keys(lat: Double, lon: Double, km: Double) -> [Key] { near(lat: lat, lon: lon, km: km).map(\.key) }

    /// `keys` with the distance from the point to the nearest edge of each, in kilometres; 0 for the one that holds it.
    public func near(lat: Double, lon: Double, km: Double) -> [(key: Key, km: Double)] {
        guard let all = lock.withLock({ shards }) else { return [] }
        let dLat = km / 111.2, dLon = km / (111.2 * max(cos(lat * .pi / 180), 0.05))
        var out: [(Key, Double)] = []
        for z in Self.zooms {
            let a = Self.tile(lat: lat + dLat, lon: lon - dLon, z: z), b = Self.tile(lat: lat - dLat, lon: lon + dLon, z: z)
            for x in a.x...max(a.x, b.x) { for y in a.y...max(a.y, b.y) {
                let k = Key(z: z, x: x, y: y)
                guard all[k] != nil else { continue }
                let d = Self.distanceKm(lat: lat, lon: lon, to: k)
                if d <= km { out.append((k, d)) }
            } }
        }
        return out.sorted { ($0.1, $0.0.z, $0.0.x, $0.0.y) < ($1.1, $1.0.z, $1.0.x, $1.0.y) }.map { (key: $0.0, km: $0.1) }
    }

    /// The shards that touch a box, with the bytes a phone downloads and keeps for them. Empty until the manifest has been read.
    public func shards(minLat: Double, minLon: Double, maxLat: Double, maxLon: Double) -> [Shard] {
        guard let all = lock.withLock({ shards }) else { return [] }
        return all.values.filter { s in
            let a = Self.tile(lat: maxLat, lon: minLon, z: s.key.z), b = Self.tile(lat: minLat, lon: maxLon, z: s.key.z)
            return (a.x...max(a.x, b.x)).contains(s.key.x) && (a.y...max(a.y, b.y)).contains(s.key.y)
        }.sorted { ($0.key.z, $0.key.x, $0.key.y) < ($1.key.z, $1.key.x, $1.key.y) }
    }

    /// Keeps shards for a saved area: fetched if needed and pinned with the manifest in the cache's pinned folder, outside its limit
    /// (NAV-5). Needs a cache made with `pinnedDirectory`.
    public func pin(_ keys: [Key]) async throws {
        try await manifest()
        guard cache.pinFromCache("\(version)/manifest.json") else { throw Failure.badManifest }
        for k in keys {
            _ = try await file(k)
            guard cache.pinFromCache(name(k)) else { throw Failure.notStored(k) }
        }
    }
    public func unpin(_ keys: [Key]) { cache.unpin(keys.map(name)) }

    /// The unpacked shard if it is on the phone already.
    public func cached(_ k: Key) -> URL? { cache.url(name(k)) }

    /// The unpacked shard as a file, fetched if needed. Two callers asking for the same shard share one download, and a caller that is
    /// cancelled (the next letter was typed) does not stop it.
    public func file(_ k: Key) async throws -> URL {
        if let u = cached(k) { return u }
        let task = lock.withLock { () -> Task<URL, Error> in
            if let t = loading[k] { return t }
            let t = Task.detached(priority: .userInitiated) { [self] in
                defer { lock.withLock { loading[k] = nil } }
                return try await fetch(k)
            }
            loading[k] = t
            return t
        }
        return try await task.value
    }

    private func fetch(_ k: Key) async throws -> URL {
        guard let want = try await manifest()[k] else { throw Failure.unknown(k) }
        let stored: Data?
        if let at = want.offset { stored = try await source(file).read(offset: at, length: want.size) } else { stored = try await reader.tile(z: k.z, x: k.x, y: k.y) }
        guard let d = stored else { throw Failure.missing(k) }
        guard Self.hex(d) == want.sha256 else { throw Failure.wrongBytes(k) }
        var raw = Data(capacity: want.rawSize)
        try StreamDecoder(.xz).write(d, finish: true) { raw.append(contentsOf: $0) }
        guard Self.hex(raw) == want.rawSha256 else { throw Failure.wrongBytes(k) }
        cache.put(name(k), raw)
        lock.withLock { counted.network += 1; counted.networkBytes += d.count }
        guard let u = cache.url(name(k)) else { throw Failure.notStored(k) }
        return u
    }

    private func name(_ k: Key) -> String { "\(version)/\(k)" }
    private static func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
    static let zooms = 8...13

    static func tile(lat: Double, lon: Double, z: Int) -> Key {
        let n = Double(1 << z), r = min(max(lat, -85), 85) * .pi / 180
        func clamp(_ v: Double) -> Int { Int(min(max(v, 0), n - 1)) }
        return Key(z: z, x: clamp((lon + 180) / 360 * n), y: clamp((1 - asinh(tan(r)) / .pi) / 2 * n))
    }

    /// Kilometres from a point to the nearest edge of a tile; 0 inside it.
    static func distanceKm(lat: Double, lon: Double, to k: Key) -> Double {
        let n = Double(1 << k.z)
        func latOf(_ y: Int) -> Double { atan(sinh(.pi * (1 - 2 * Double(y) / n))) * 180 / .pi }
        let west = Double(k.x) / n * 360 - 180, east = Double(k.x + 1) / n * 360 - 180
        let dy = max(latOf(k.y + 1) - lat, lat - latOf(k.y), 0) * 111.2
        let dx = max(west - lon, lon - east, 0) * 111.2 * cos(lat * .pi / 180)
        return (dx * dx + dy * dy).squareRoot()
    }

    static func parse(_ d: Data) throws -> [Key: Shard] {
        struct Manifest: Decodable {
            struct Row: Decodable { var z: Int, x: Int, y: Int, size: Int, raw: Int, sha256: String, raw_sha256: String, offset: UInt64? }
            var format: String, format_major: Int, shards: [Row]
        }
        guard let m = try? JSONDecoder().decode(Manifest.self, from: d), m.format == "lowbridge-search-shards", m.format_major == 1 else { throw Failure.badManifest }
        return Dictionary(m.shards.map { r in
            let k = Key(z: r.z, x: r.x, y: r.y)
            return (k, Shard(key: k, size: r.size, rawSize: r.raw, sha256: r.sha256, rawSha256: r.raw_sha256, offset: r.offset))
        }, uniquingKeysWith: { a, _ in a })
    }
}
