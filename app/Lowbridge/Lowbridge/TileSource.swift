import Foundation
import LowbridgeRegions
import MapLibre
import SwiftUI
import UIKit

/// WW-2: the map's real tile source. MapLibre asks for ordinary `https://<host>/<version>/{z}/{x}/{y}` tiles; `TileURLProtocol`
/// answers them from `TileProvider` in the order saved offline area (the installed region's `nc.pmtiles`), then the on-phone
/// disk cache, then the network (range requests on the US basemap in our R2 bucket, read through `PMTilesReader`).
///
/// Which file is "the" basemap comes from `world.json` (the manifest, `scripts/ww/publish_basemap.sh`): the cached copy from
/// the last run decides at launch, so the first draw never waits for the network; the manifest is refreshed in the
/// background and a new version switches the source (new version = new URL = no stale directories) and reloads the style.
final class TileSource: @unchecked Sendable {
    static let shared = TileSource()
    /// The host the style's tile URLs use; nothing is ever sent to it (`TileURLProtocol` answers first).
    static let host = "tiles.lowbridge.invalid"
    /// Aditya's bucket on its public r2.dev address. Fine for his own devices; a custom domain with a long Cache-Control is
    /// an open item before anyone else uses the app (results/ww/WW-1.md). `-tilebase <url>` points the app elsewhere.
    static let publicBase = URL(string: "https://pub-beb60f9e073c4c5d991bb0788acb0a90.r2.dev")!
    /// NAV-8b debug: `-tilemaxzoom 13` makes the map ask for no tile past z13 and stretch z13 tiles instead, which is what the map would
    /// look like with the basemap's z14 level removed (docs/data-refresh.md, "Trimming the core"). 14 unless given.
    static var styleMaxZoom: Int { min(14, max(0, UserDefaults.standard.string(forKey: "tilemaxzoom").flatMap { Int($0) } ?? 14)) }  // launch arguments arrive as strings
    static var baseURL: URL { UserDefaults.standard.string(forKey: "tilebase").flatMap { URL(string: $0) } ?? publicBase }
    /// Off only for the WW-0 debug path (`-streamtiles YES`), which reads one NC file through MapLibre itself.
    static var enabled: Bool { !TileStream.enabled }
    /// `-nosaved 1`: leave saved areas out (so a device with North Carolina installed still measures the network path).
    static let debug = UserDefaults.standard.bool(forKey: "tiledebug")
    static var ignoreSaved: Bool { UserDefaults.standard.bool(forKey: "nosaved") }

    static let changed = Notification.Name("app.lowbridge.tileSourceChanged")
    static let cacheLimitKey = "tileCacheMB"
    static var cacheLimitMB: Int {
        get { UserDefaults.standard.object(forKey: cacheLimitKey) == nil ? 500 : UserDefaults.standard.integer(forKey: cacheLimitKey) }
        set { UserDefaults.standard.set(newValue, forKey: cacheLimitKey); shared.cache.limitBytes = Int64(newValue) << 20 }
    }

    let cache = TileDiskCache(directory: URL.cachesDirectory.appending(path: "tilecache", directoryHint: .isDirectory),
                              limitBytes: Int64(TileSource.cacheLimitMB) << 20, pinnedDirectory: OfflineStorage.tilePins)  // NAV-5: saved areas live in the pins, outside the cap
    let provider: TileProvider
    private let lock = NSLock()
    private var served: [String: Int] = [:]
    private var manifest: WorldManifest?
    private var lastRefresh = Date.distantPast
    private var refreshing = false

    /// What the style puts in its tile URLs: the data version, or "pending" until the first manifest is known (saved areas
    /// and the cache still answer under it).
    var version: String { lock.withLock { manifest?.version ?? "pending" } }
    /// Tiles answered so far by where they came from (saved, cache, network), empty and failed: for the benches and the Settings line.
    var counts: [String: Int] { lock.withLock { served } }
    func served(_ kind: String) { lock.withLock { served[kind, default: 0] += 1 } }
    var tileTemplate: String { "https://\(Self.host)/\(version)/{z}/{x}/{y}" }

    static var manifestURL: URL { URL.cachesDirectory.appending(path: "world.json") }
    private var identityURL: URL { cache.directoryURL.appending(path: "identity.json") }

    private init() {
        let m = (try? Data(contentsOf: Self.manifestURL)).flatMap { try? WorldManifest.decode($0) }
        manifest = m
        let v = m?.version ?? "pending"
        let c = cache
        provider = TileProvider(version: v, remote: m.flatMap { Self.reader(for: $0, cache: c) }, cache: c)
    }

    /// Called once at launch, before any map exists.
    func start() {
        guard Self.enabled else { return }
        if UserDefaults.standard.bool(forKey: "clearcache") { cache.clear() }  // `-clearcache 1`: a cold start for the benches
        let c = NotificationCenter.default
        c.addObserver(forName: .mapDataClosing, object: nil, queue: nil) { [self] _ in Task { await provider.setSaved([]) } }
        c.addObserver(forName: .mapDataOpened, object: nil, queue: nil) { [self] _ in refreshSaved() }
        c.addObserver(forName: .regionsChanged, object: nil, queue: nil) { [self] _ in refreshSaved() }
        c.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [self] _ in refreshIfStale() }
        refreshSaved()
        Task { await refresh() }
    }

    /// A reader on the current basemap file, for saving an area (nil until the first manifest is known).
    func remoteReader() -> PMTilesReader? { lock.withLock { manifest }.flatMap { Self.reader(for: $0, cache: cache) } }

    private func refreshSaved() {
        let readers: [PMTilesReader] = {
            guard !Self.ignoreSaved else { return [] }
            let url = DataFiles.url(.tiles)
            return FileManager.default.fileExists(atPath: url.path) ? [PMTilesReader(source: FileByteSource(url: url))] : []
        }()
        Task { await provider.setSaved(readers) }
    }

    private func refreshIfStale() {
        if Date().timeIntervalSince(lock.withLock { lastRefresh }) > 600 { Task { await refresh() } }
    }

    // MARK: manifest

    /// Reads `world.json`; a new version (or a changed file under the same version) switches the source. Offline: nothing happens.
    func refresh() async {
        guard lock.withLock({ let r = refreshing; refreshing = true; return !r }) else { return }
        defer { lock.withLock { refreshing = false; lastRefresh = Date() } }
        if NetCut.isCut { return }
        var req = URLRequest(url: Self.baseURL.appending(path: "world.json"))
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        guard let (data, resp) = try? await NetMeter.shared.rawSession.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let m = try? WorldManifest.decode(data), !m.coverage.isEmpty, Self.reader(for: m, cache: cache) != nil
        else {
            // A first launch with no network has no map source at all: keep asking until one manifest has been read.
            if lock.withLock({ manifest == nil }) { Task { [weak self] in try? await Task.sleep(for: .seconds(20)); await self?.refresh() } }
            return
        }
        let old = lock.withLock { manifest }
        try? data.write(to: Self.manifestURL, options: .atomic)
        await MainActor.run { WorldCoverage.shared.reload() }  // WW-19: the coverage shape comes from the same file
        if old?.version != m.version {
            lock.withLock { manifest = m }
            await provider.use(version: m.version, remote: Self.reader(for: m, cache: cache))
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
        await checkIdentity(m)
    }

    /// "ETag checked": the file under this version must be the one the cache was filled from. One 1-byte range read; a different
    /// ETag or size (someone re-uploaded under the same version folder) drops the version's cached pieces and reloads the map.
    private func checkIdentity(_ m: WorldManifest) async {
        guard let file = m.basemaps.first(where: { $0.file != nil })?.file else { return }
        var req = URLRequest(url: Self.baseURL.appending(path: file))
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        guard let (_, resp) = try? await NetMeter.shared.rawSession.data(for: req), let h = resp as? HTTPURLResponse, h.statusCode == 206,
              let etag = h.value(forHTTPHeaderField: "ETag"), let total = h.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int($0) })
        else { return }
        let now = Identity(version: m.version, etag: etag, size: total)
        let before = (try? Data(contentsOf: identityURL)).flatMap { try? JSONDecoder().decode(Identity.self, from: $0) }
        try? FileManager.default.createDirectory(at: cache.directoryURL, withIntermediateDirectories: true)
        try? JSONEncoder().encode(now).write(to: identityURL, options: .atomic)
        if let before, before.version == now.version, before != now { await fileChanged(version: m.version) }
    }

    private struct Identity: Codable, Equatable { var version: String, etag: String, size: Int }

    /// The remote file changed under a version we hold (a 412 on a conditional range read, or a different ETag): forget its cached
    /// pieces and directories (a fresh reader) and redraw.
    func fileChanged(version v: String) async {
        guard let m = lock.withLock({ manifest }), m.version == v else { return }
        cache.remove(version: v)
        await provider.use(version: "", remote: nil)  // force the switch below
        await provider.use(version: v, remote: Self.reader(for: m, cache: cache))
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private static func reader(for m: WorldManifest, cache: TileDiskCache) -> PMTilesReader? {
        guard let file = m.basemaps.first(where: { $0.file != nil })?.file else { return nil }
        return PMTilesReader(source: HTTPByteSource(url: baseURL.appending(path: file), version: m.version), directoryCache: cache, cachePrefix: m.version)
    }

    // MARK: settings

    /// Clears the on-phone cache, and MapLibre's own copy of what it was given.
    func clearCache() {
        cache.clear()
        MLNOfflineStorage.shared.clearAmbientCache { _ in }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// Range requests on one file, pinned to the ETag the first answer carried (`If-Match`): if the file is replaced mid-session
/// the server answers 412 and the next read fails, instead of mixing two versions' bytes.
final class HTTPByteSource: ByteSource, @unchecked Sendable {
    struct Failure: Error, CustomStringConvertible { var description: String }
    let url: URL, version: String
    private let lock = NSLock()
    private var etag: String?

    init(url: URL, version: String) { self.url = url; self.version = version }

    func read(offset: UInt64, length: Int) async throws -> Data {
        if NetCut.isCut { NetCut.blocked(url.lastPathComponent); throw URLError(.notConnectedToInternet) }  // NAV-5: `-cellNetCutFile` cuts the map too
        var req = URLRequest(url: url)
        req.setValue("bytes=\(offset)-\(offset + UInt64(length) - 1)", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if let e = lock.withLock({ etag }) { req.setValue(e, forHTTPHeaderField: "If-Match") }
        let (data, resp) = try await NetMeter.shared.rawSession.data(for: req)
        guard let h = resp as? HTTPURLResponse else { throw Failure(description: "no response") }
        if h.statusCode == 412 {
            Task { await TileSource.shared.fileChanged(version: version) }
            throw Failure(description: "the file changed under this version")
        }
        guard h.statusCode == 206 else { throw Failure(description: "HTTP \(h.statusCode)") }
        if let e = h.value(forHTTPHeaderField: "ETag") { lock.withLock { if etag == nil { etag = e } } }
        return data
    }
}

/// Serves the style's tile URLs. Registered on MapLibre's URLSession (`NetMeter`), so tile requests never reach the network
/// as such: what goes out are the range reads of `HTTPByteSource`, and a tile that is saved or cached costs none.
final class TileURLProtocol: URLProtocol {
    private var loading: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == TileSource.host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // /<version>/<z>/<x>/<y>
        let p = (request.url?.path() ?? "").split(separator: "/")
        guard p.count == 4, let z = Int(p[1]), let x = Int(p[2]), let y = Int(p[3]) else { return finish(status: 404, body: nil) }
        let version = String(p[0])
        loading = Task { [weak self] in
            let a = await TileSource.shared.provider.tile(version: version, z: z, x: x, y: y)
            if TileSource.debug {
                let r: String
                switch a { case .tile(let d, let s): r = "\(s) \(d.count)"; case .unavailable(let m): r = "unavailable \(m)"; case .empty: r = "empty" }
                NSLog("TILE %@", "\(version) \(z)/\(x)/\(y) \(r)")
            }
            guard let self, !Task.isCancelled else { return }
            switch a {
            case .tile(let d, let src): TileSource.shared.served(src.rawValue); self.finish(status: 200, body: d, z: z, y: y)
            case .empty: TileSource.shared.served("empty"); self.finish(status: 404, body: nil)
            case .unavailable: TileSource.shared.served("failed"); self.client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
        }
    }

    override func stopLoading() { loading?.cancel() }

    private func finish(status: Int, body: Data?, z: Int = 0, y: Int = 0) {
        let headers = ["Content-Type": "application/vnd.mapbox-vector-tile", "Cache-Control": "max-age=300"]
        // Stored gzip; MapLibre gets plain protobuf (a custom URLProtocol's Content-Encoding is not undone by URLSession).
        var body = body
        if let b = body, b.starts(with: [0x1f, 0x8b]) { body = try? PMTiles.gunzip(b) }
        // Rounded road bends for the overzoomed z13/z14 tiles. Here on the loading task, not the main thread; the cache keeps the tile as it came.
        if let b = body { body = RoadSmoothing.smooth(tile: b, z: z, y: y) }
        let r = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
        if let body { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Settings > Advanced > Map cache: what the streamed map keeps on this phone, its limit, and Clear.
struct TileCacheSection: View {
    @State private var used: Int64 = 0
    @State private var limit = TileSource.cacheLimitMB
    @State private var confirm = false

    var body: some View {
        Section {
            LabeledContent("In use", value: Self.mb(used))
            Stepper("Limit \(limit) MB", value: $limit, in: 100...5000, step: 100)
                .onChange(of: limit) { _, v in TileSource.cacheLimitMB = v; refresh() }
            Button("Clear map cache", role: .destructive) { confirm = true }
                .confirmationDialog("Clear the map cache?", isPresented: $confirm, titleVisibility: .visible) {
                    Button("Clear", role: .destructive) { TileSource.shared.clearCache(); refresh() }
                } message: { Text("Map pieces are downloaded again when you look at them. Saved areas are not touched.") }
        } header: { Text("Map cache") } footer: {
            Text("Pieces of the map you looked at, kept so they draw at once and without a connection. The least recently used go first when the limit is reached.")
        }
        .onAppear(perform: refresh)
    }

    private func refresh() { used = TileSource.shared.cache.totalBytes }
    private static func mb(_ b: Int64) -> String { String(format: "%.1f MB", Double(b) / 1_048_576) }
}
