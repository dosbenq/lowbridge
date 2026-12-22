import Foundation

/// WW-2: answers "give me tile z/x/y" in the order saved offline area, then disk cache, then network. Pure logic over
/// `PMTilesReader`s and a `TileDiskCache`: the app's URLProtocol only turns its answers into HTTP responses.
public actor TileProvider {
    public enum Source: String, Sendable { case saved, pinned, cache, network }
    public enum Answer: Sendable {
        /// Bytes as stored in the archives (gzip for Protomaps files).
        case tile(Data, Source)
        /// There is no tile here (sea, or outside the data): MapLibre should treat the tile as empty.
        case empty
        /// The network was needed and failed. Nothing is cached; MapLibre may ask again.
        case unavailable(String)
    }

    public struct Stats: Sendable, Equatable {
        public var saved = 0, pinned = 0, cache = 0, network = 0, empty = 0, failed = 0, networkBytes = 0
    }

    private var saved: [PMTilesReader]
    private var remote: PMTilesReader?
    private let cache: TileDiskCache
    public private(set) var version: String
    private var inflight: [String: Task<Answer, Never>] = [:]
    public private(set) var stats = Stats()

    public init(version: String, remote: PMTilesReader?, saved: [PMTilesReader] = [], cache: TileDiskCache) {
        self.version = version; self.remote = remote; self.saved = saved; self.cache = cache
    }

    /// Saved areas answer first for everything inside their bounds (that is what "saved" means: no network for it).
    public func setSaved(_ readers: [PMTilesReader]) { saved = readers }

    /// A new data version: later tiles come from `remote`; the cache of every other version goes.
    public func use(version: String, remote: PMTilesReader?) {
        guard version != self.version else { return }
        self.version = version; self.remote = remote
        inflight = [:]
        cache.remove(versionsExcept: [version])
    }

    public func tile(version v: String, z: Int, x: Int, y: Int) async -> Answer {
        guard v == version else { return .empty }  // an old style asking after a version change: the style is being reloaded
        let key = "\(v)/\(z)/\(x)/\(y)"
        if let t = inflight[key] { return await t.value }
        let task = Task { await self.resolve(key, z, x, y) }
        inflight[key] = task
        let a = await task.value
        inflight[key] = nil
        return a
    }

    public func resetStats() { stats = Stats() }

    private func resolve(_ key: String, _ z: Int, _ x: Int, _ y: Int) async -> Answer {
        for r in saved {
            if (try? await r.covers(z: z, x: x, y: y)) == true {
                if let d = try? await r.tile(z: z, x: x, y: y) { stats.saved += 1; return .tile(d, .saved) }
                stats.empty += 1
                return .empty
            }
        }
        // NAV-5: saved areas and trips. Keyed by z/x/y alone; an empty value is a tile the basemap does not have there.
        if let d = cache.getPinned("t/\(z)/\(x)/\(y)") {
            if d.isEmpty { stats.empty += 1; return .empty }
            stats.pinned += 1; return .tile(d, .pinned)
        }
        if let d = cache.get(key) { stats.cache += 1; return .tile(d, .cache) }
        guard let remote else { stats.failed += 1; return .unavailable("no map source yet") }
        do {
            if let d = try await remote.tile(z: z, x: x, y: y) {
                cache.put(key, d)
                stats.network += 1; stats.networkBytes += d.count
                return .tile(d, .network)
            }
            stats.empty += 1
            return .empty
        } catch {
            stats.failed += 1
            return .unavailable("\(error)")
        }
    }
}
