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

    func keys(lat: Double, lon: Double, km: Double) -> [Ref] {
        base.keys(lat: lat, lon: lon, km: km).map { Ref(layer: nil, key: $0) }
            + (layers?.sources ?? []).flatMap { s in (layers?.archive(s.slug)?.keys(lat: lat, lon: lon, km: km) ?? []).map { Ref(layer: s.slug, key: $0) } }
    }

    private func archive(_ r: Ref) -> ShardArchive? { r.layer.map { layers?.archive($0) } ?? base }
    func cached(_ r: Ref) -> URL? { archive(r)?.cached(r.key) }
    func file(_ r: Ref) async throws -> URL {
        guard let a = archive(r) else { throw ShardArchive.Failure.unknown(r.key) }
        return try await a.file(r.key)
    }
}
