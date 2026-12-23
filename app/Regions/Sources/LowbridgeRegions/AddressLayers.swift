import Foundation

/// NAV-4: address sources that are not part of the search shards (docs/interfaces/search.md, "Address layers"): one file per source, each looked up
/// next to the shards. A source is dropped by a manifest without it, or on the phone with `off`; no other file changes.
public final class AddressLayers: @unchecked Sendable {
    public struct Source: Sendable, Equatable, Decodable {
        public var id: String, slug: String, name: String, state: String, credit: String, licence: String, link: String, notice: String
        public var file: String, size: Int, address_points: Int
        var shards: [Row]
        struct Row: Sendable, Equatable, Decodable { var z: Int, x: Int, y: Int, size: Int, raw: Int, sha256: String, raw_sha256: String, offset: UInt64? }
    }

    public let version: String
    private let cache: TileDiskCache, open: @Sendable (String) -> ByteSource, off: Set<String>, bundled: Data?
    private let lock = NSLock()
    private var loaded: [(source: Source, archive: ShardArchive)]?

    /// `off`: slugs of sources not to use. `bundled`: this version's manifest from the app. `source` opens a file of the version by name (`manifest.json`, `<slug>-<hash>.pmtiles`).
    public init(version: String, cache: TileDiskCache, off: Set<String> = [], bundled: Data? = nil, source: @escaping @Sendable (String) -> ByteSource) {
        self.version = version; self.cache = cache; self.off = off; self.bundled = bundled; open = source
    }

    /// The sources in use, once `load` has read the manifest.
    public var sources: [Source] { lock.withLock { loaded?.map(\.source) ?? [] } }
    public var isReady: Bool { lock.withLock { loaded != nil } }

    /// Reads the manifest, from the cache or the source.
    public func load() async throws {
        if isReady { return }
        let key = "\(version)/addresses.json"
        var list: [Source]
        if let b = bundled, let l = try? Self.parse(b) { list = l } else if let d = cache.get(key), let l = try? Self.parse(d) { list = l } else {
            let d = try await open("manifest.json").read(offset: 0, length: 8 << 20)
            list = try Self.parse(d)
            cache.put(key, d)
        }
        list.removeAll { off.contains($0.slug) }
        let all = list.map { s -> (Source, ShardArchive) in
            let shards = Dictionary(s.shards.map { r in
                let k = ShardArchive.Key(z: r.z, x: r.x, y: r.y)
                return (k, ShardArchive.Shard(key: k, size: r.size, rawSize: r.raw, sha256: r.sha256, rawSha256: r.raw_sha256, offset: r.offset))
            }, uniquingKeysWith: { a, _ in a })
            // the file's name carries its hash, so what is cached of it stays good under a later manifest
            return (s, ShardArchive(version: "addr-" + s.file.replacingOccurrences(of: ".pmtiles", with: ""), file: s.file, shards: shards, cache: cache, source: open))
        }
        lock.withLock { loaded = all }
    }

    public func archive(_ slug: String) -> ShardArchive? { lock.withLock { loaded?.first { $0.source.slug == slug }?.archive } }

    static func parse(_ d: Data) throws -> [Source] {
        struct Manifest: Decodable { var format: String, format_major: Int, sources: [Source] }
        guard let m = try? JSONDecoder().decode(Manifest.self, from: d), m.format == "lowbridge-address-layers", m.format_major == 1 else { throw ShardArchive.Failure.badManifest }
        return m.sources
    }
}
