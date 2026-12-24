import CryptoKit
import Foundation

/// WW-7: graph cells (docs/interfaces/graph_cells.md) read with the same pieces as the streamed basemap: one PMTiles file per level
/// in the bucket, `PMTilesReader` for the range reads and `TileDiskCache` for what stays on the phone. `cells.json` next to the files
/// lists every cell with its sha256; a cell is checked against it before it is cached, so a damaged download is never kept.
///
/// Keys in the cache start with the data version, like the basemap's. Use a cache directory of its own: `TileProvider` drops every
/// version but the basemap's from its cache when the basemap changes.
public final class CellArchive: @unchecked Sendable {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case badPath(String), unknownCell(String), missing(String), wrongBytes(String), badIndex
        public var description: String {
            switch self {
            case .badPath(let p): return "not a cell path: \(p)"
            case .unknownCell(let k): return "cells.json does not list \(k)"
            case .missing(let k): return "the file has no cell \(k)"
            case .wrongBytes(let k): return "cell \(k) does not match its sha256"
            case .badIndex: return "cells.json cannot be read"
            }
        }
    }

    public struct Stats: Sendable, Equatable { public var network = 0, networkBytes = 0, cache = 0 }

    public let version: String
    private let cache: TileDiskCache
    private let source: @Sendable (String) -> ByteSource
    private let lock = NSLock()
    private var readers: [String: PMTilesReader] = [:]
    private var hashes: [String: String]?
    private var counted = Stats()
    public var stats: Stats { lock.withLock { counted } }
    public func resetStats() { lock.withLock { counted = Stats() } }

    /// `source` opens a file of this version by name (`cells.json`, `local.pmtiles`): HTTPS range reads in the app, files in tests.
    public init(version: String, cache: TileDiskCache, source: @escaping @Sendable (String) -> ByteSource) {
        self.version = version; self.cache = cache; self.source = source
    }

    /// `cells.json`, from the cache or the source. A version's index never changes (a new build is a new version).
    public func index() async throws -> Data {
        let key = "\(version)/cells.json"
        if let d = cache.get(key), (try? Self.parse(d)) != nil { return d }
        let d = try await source("cells.json").read(offset: 0, length: 8 << 20)
        let h = try Self.parse(d)
        cache.put(key, d)
        lock.withLock { hashes = h; counted.network += 1; counted.networkBytes += d.count }
        return d
    }

    /// The stored bytes of one cell, by the path the engine's `CellStore` asks for (`local/10/282/404.cell.xz`, or `cells.json`).
    public func file(_ path: String) async throws -> Data {
        if path == "cells.json" { return try await index() }
        let suffix = ".cell.xz"
        guard path.hasSuffix(suffix) else { throw Failure.badPath(path) }
        let key = String(path.dropLast(suffix.count)), p = key.split(separator: "/")
        guard p.count == 4, let z = Int(p[1]), let x = Int(p[2]), let y = Int(p[3]) else { throw Failure.badPath(path) }
        let ck = "\(version)/\(key)"
        if let d = cache.get(ck) { lock.withLock { counted.cache += 1 }; return d }
        guard let want = try await sha256(of: key) else { throw Failure.unknownCell(key) }
        // One stalled or refused request must not fail a whole trip: a long trip reads hundreds of cells. No retry with no connection.
        var got: Data?
        for attempt in 1...3 {
            do { got = try await reader(String(p[0])).tile(z: z, x: x, y: y); break }
            catch {
                if attempt == 3 || Task.isCancelled || (error as? URLError)?.code == .notConnectedToInternet { throw error }
                try await Task.sleep(for: .milliseconds(attempt * 700))
            }
        }
        guard let d = got else { throw Failure.missing(key) }
        guard SHA256.hash(data: d).map({ String(format: "%02x", $0) }).joined() == want else { throw Failure.wrongBytes(key) }
        cache.put(ck, d)
        lock.withLock { counted.network += 1; counted.networkBytes += d.count }
        return d
    }

    /// Several cells at the same time, `parallel` at once, by path. The first failure cancels the rest and is thrown.
    public func files(_ paths: [String], parallel: Int) async throws -> [String: Data] {
        _ = try await index()  // once, before the reads that check against it
        return try await withThrowingTaskGroup(of: (String, Data).self) { group in
            var out: [String: Data] = [:], next = paths.makeIterator()
            for _ in 0..<max(1, parallel) { if let p = next.next() { group.addTask { (p, try await self.file(p)) } } }
            while let (p, d) = try await group.next() {
                out[p] = d
                if let p = next.next() { group.addTask { (p, try await self.file(p)) } }
            }
            return out
        }
    }

    private func reader(_ level: String) -> PMTilesReader {
        lock.withLock {
            if let r = readers[level] { return r }
            let r = PMTilesReader(source: source("\(level).pmtiles"), directoryCache: cache, cachePrefix: "\(version)/\(level)")
            readers[level] = r
            return r
        }
    }

    private func sha256(of key: String) async throws -> String? {
        if let h = lock.withLock({ hashes }) { return h[key] }
        let h = try Self.parse(try await index())
        lock.withLock { hashes = h }
        return h[key]
    }

    static func parse(_ d: Data) throws -> [String: String] {
        struct Index: Decodable {
            struct Row: Decodable { var key: String, sha256: String }
            var format_major: Int, cells: [Row]
        }
        guard let i = try? JSONDecoder().decode(Index.self, from: d), i.format_major == 1 else { throw Failure.badIndex }
        return Dictionary(i.cells.map { ($0.key, $0.sha256) }, uniquingKeysWith: { a, _ in a })
    }
}
