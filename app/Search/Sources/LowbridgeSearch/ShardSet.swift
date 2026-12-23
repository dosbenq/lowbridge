import Foundation
import LowbridgeRegions

/// The search shards and the address layers, asked together: which files cover a place, and where they are on the phone.
final class ShardSet: @unchecked Sendable {
    /// A shard of the search set (`layer` nil) or of one address source.
    struct Ref: Hashable, Sendable {
        var layer: String?
        var key: ShardArchive.Key
    }

    let base: ShardArchive, layers: AddressLayers?
    private let lock = NSLock()
    private var layersFailed = Date.distantPast

    init(base: ShardArchive, layers: AddressLayers?) { self.base = base; self.layers = layers }

    var isReady: Bool { base.isReady && (layers.map { $0.isReady || waiting } ?? true) }
    var manifestIsCached: Bool { base.manifestIsCached }
    private var waiting: Bool { lock.withLock { Date().timeIntervalSince(layersFailed) < 600 } }

    /// The search set is needed; the address layers are extra, so when they cannot be read search goes on without them.
    func load() async throws {
        try await base.manifest()
        guard let layers, !layers.isReady, !waiting else { return }
        do { try await layers.load() } catch { lock.withLock { layersFailed = Date() } }
    }

    /// A shard and how far its nearest edge is from the place asked about.
    struct Piece { var ref: Ref, km: Double }

    /// The shards within `km`, nearest first, the search set's before an address source's at the same distance. Address sources only when asked:
    /// they hold nothing but house numbers, and some are large.
    func near(lat: Double, lon: Double, km: Double, addresses: Bool) -> [Piece] {
        var out = base.near(lat: lat, lon: lon, km: km).map { Piece(ref: Ref(layer: nil, key: $0.key), km: $0.km) }
        if addresses, let layers {
            for s in layers.sources { out += (layers.archive(s.slug)?.near(lat: lat, lon: lon, km: km) ?? []).map { Piece(ref: Ref(layer: s.slug, key: $0.key), km: $0.km) } }
        }
        return out.enumerated().sorted { ($0.element.km, $0.offset) < ($1.element.km, $1.offset) }.map(\.element)
    }

    private func archive(_ r: Ref) -> ShardArchive? { r.layer.map { layers?.archive($0) } ?? base }
    func cached(_ r: Ref) -> URL? { archive(r)?.cached(r.key) }
    func file(_ r: Ref) async throws -> URL {
        guard let a = archive(r) else { throw ShardArchive.Failure.unknown(r.key) }
        return try await a.file(r.key)
    }
}
