import Foundation
import LowbridgeEngine
import LowbridgeRegions
import os

/// WW-7: where the engine's `CellStore` gets graph cells from on the phone: the streamed map's reader and cache (`PMTilesReader` over
/// `HTTPByteSource` on the same R2 bucket and metered session, `TileDiskCache` on disk), through `CellArchive`.
///
/// `CellFetcher` is synchronous because the corridor loop is: call it from a routing queue or a thread of its own, never from the main
/// thread or a Swift concurrency task. One round's cells are fetched at the same time, `parallel` at once.
/// `-cellbase <url>` points it at another host, `-cellversion <v>` at another published set.
final class CellSource: CellFetcher, @unchecked Sendable {
    /// The published set this build reads: `<bucket>/cells/<version>/`. The 50 states and DC, cell format v1, from OSM data of 2026-12-15.
    static let defaultVersion = "us-20261215-v1"
    /// NAV-8: `-cellversion` (debug), else the version the manifest names (`world.json`, last fetched copy), else the one built in. The
    /// bundled graph-connectivity table (`cell-components.json`) belongs to the built-in version; a refresh ships both together.
    static var version: String {
        UserDefaults.standard.string(forKey: "cellversion") ?? manifestVersion ?? defaultVersion
    }
    static var manifestVersion: String? {
        (try? Data(contentsOf: TileSource.manifestURL)).flatMap { try? WorldManifest.decode($0) }?.cells?.version
    }
    static var baseURL: URL { UserDefaults.standard.string(forKey: "cellbase").flatMap { URL(string: $0) } ?? TileSource.baseURL }
    /// Its own folder: the map's cache drops everything that is not the basemap's version when the basemap changes.
    /// One instance for the whole app (NAV-5): routing, the saved areas and the settings screen share its index, so what one
    /// downloads the others see at once and the cap counts everything. Saved areas are in its pinned folder, outside the cap.
    static let sharedCache = TileDiskCache(directory: URL.cachesDirectory.appending(path: "cellcache", directoryHint: .isDirectory),
                                           limitBytes: Int64(cacheLimitMB) << 20, pinnedDirectory: OfflineStorage.cellPins)
    static func makeCache() -> TileDiskCache { sharedCache }
    static let cacheLimitKey = "cellCacheMB"
    static var cacheLimitMB: Int {
        get { UserDefaults.standard.object(forKey: cacheLimitKey) == nil ? 300 : UserDefaults.standard.integer(forKey: cacheLimitKey) }
        set { UserDefaults.standard.set(newValue, forKey: cacheLimitKey); sharedCache.limitBytes = Int64(newValue) << 20 }
    }

    let archive: CellArchive
    let parallel = 6, timeout: Double = 120
    private let lock = NSLock()
    private var ready: [String: Data] = [:]

    init(cache: TileDiskCache) {
        let v = Self.version, root = Self.baseURL.appending(path: "cells/\(v)")
        archive = CellArchive(version: v, cache: cache) { CuttableSource(inner: HTTPByteSource(url: root.appending(path: $0), version: "cells/\(v)")) }
    }

    /// `-cellNetCutFile <path>`: while a file exists at that path, every network read fails as if the phone had no connection (what is
    /// cached still reads). For testing on the simulator, which has no airplane mode.
    private struct CuttableSource: ByteSource {
        let inner: ByteSource
        func read(offset: UInt64, length: Int) async throws -> Data {
            if NetCut.isCut { NetCut.blocked("cells"); throw URLError(.notConnectedToInternet) }
            return try await inner.read(offset: offset, length: length)
        }
    }

    func fetch(_ path: String) throws -> Data {
        if let d = lock.withLock({ ready.removeValue(forKey: path) }) { return d }
        let a = archive
        return try wait(nil) { try await a.file(path) }
    }

    func prefetch(_ paths: [String], cancel: CancelToken?) throws {
        let a = archive, n = parallel
        let got = try wait(cancel) {
            _ = try await a.index()  // once, before the reads that check against it
            return try await withThrowingTaskGroup(of: (String, Data).self) { group in
                var out: [String: Data] = [:], next = paths.makeIterator()
                func add() { if let p = next.next() { group.addTask { (p, try await a.file(p)) } } }
                for _ in 0..<n { add() }
                while let (p, d) = try await group.next() { out[p] = d; add() }
                return out
            }
        }
        lock.withLock { ready.merge(got) { $1 } }
    }

    /// Runs `work` and blocks for its result. A cancelled route or `timeout` seconds cancels the requests and throws, so a phone with no
    /// connection gets an error instead of waiting.
    private func wait<T: Sendable>(_ cancel: CancelToken?, _ work: @escaping @Sendable () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        let box = OSAllocatedUnfairLock<Result<T, Error>?>(initialState: nil)
        let task = Task.detached {
            let r: Result<T, Error>
            do { r = .success(try await work()) } catch { r = .failure(error) }
            box.withLock { $0 = r }
            done.signal()
        }
        let deadline = DispatchTime.now() + timeout
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if cancel?.isCancelled == true { task.cancel(); throw CancellationError() }
            if DispatchTime.now() > deadline { task.cancel(); throw URLError(.timedOut) }
        }
        return try box.withLock { $0! }.get()
    }
}
