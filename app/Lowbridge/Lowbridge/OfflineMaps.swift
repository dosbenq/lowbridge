import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeRegions
import Network
import Observation
import os

/// NAV-5 (WW-14, WW-9): saved areas and trips, the corridor prefetch while driving, and what the app knows about the connection.

/// Where saved data lives: Application Support (iOS never purges it, unlike Caches), not backed up, outside the cache caps.
enum OfflineStorage {
    static let root = URL.applicationSupportDirectory.appending(path: "offline", directoryHint: .isDirectory)
    static var tilePins: URL { root.appending(path: "tiles", directoryHint: .isDirectory) }
    static var cellPins: URL { root.appending(path: "cells", directoryHint: .isDirectory) }
    static var areasFile: URL { root.appending(path: "areas.json") }
    static func planFile(_ id: String) -> URL { root.appending(path: "plan-\(id).json") }
}

/// `-cellNetCutFile <path>`: while a file exists there, every network read of the app (tiles, the manifest, cells) fails as if the phone
/// had no connection. The simulator has no airplane mode. `blockedReads` counts the reads that were refused, so a test can tell that
/// the app tried the network and was kept from it (or, at zero, never tried).
enum NetCut {
    static let flag = UserDefaults.standard.string(forKey: "cellNetCutFile")
    static var isCut: Bool { flag.map { FileManager.default.fileExists(atPath: $0) } ?? false }
    private static let count = OSAllocatedUnfairLock(initialState: [String: Int]())
    static func blocked(_ what: String = "read") { count.withLock { $0[what, default: 0] += 1 } }
    static var blockedReads: Int { count.withLock { $0.values.reduce(0, +) } }
    static var blockedBy: [String: Int] { count.withLock { $0 } }
}

/// `-cellRefuseFile <path>`: while a file exists there, the planning of a whole trip from cells is refused with `too_many_roads` after the first stretch of a
/// long trip has been shown (what a trip too big for the phone's road limit gets). Test-only: lets a drive show the message and the waits for a refusal
/// of the rest of the trip. Remove the file and the next try plans the trip. Nothing happens without the argument.
enum RefuseRest {
    static let flag = UserDefaults.standard.string(forKey: "cellRefuseFile")
    static var isOn: Bool { flag.map { FileManager.default.fileExists(atPath: $0) } ?? false }
}

/// Online or not, and whether the connection is a metered one. `-forceCellular YES` makes every connection count as cellular (the
/// simulator has none), for testing the Wi-Fi-only rule.
@MainActor @Observable
final class NetState {
    static let shared = NetState()
    private(set) var online = true
    private(set) var expensive = false
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let flags = OSAllocatedUnfairLock(initialState: (online: true, expensive: false))
    static let forceCellular = UserDefaults.standard.bool(forKey: "forceCellular")

    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            let on = p.status == .satisfied, exp = p.isExpensive || p.isConstrained || Self.forceCellular
            self?.flags.withLock { $0 = (on, exp) }
            Task { @MainActor in self?.refresh() }
        }
        monitor.start(queue: DispatchQueue(label: "app.lowbridge.netstate"))
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }

    func refresh() {
        let f = flags.withLock { $0 }
        let on = f.online && !NetCut.isCut
        if on != online { online = on }
        if f.expensive != expensive { expensive = f.expensive }
    }

    /// Safe from any thread.
    nonisolated var isExpensiveNow: Bool { flags.withLock { $0.expensive } || Self.forceCellular }
    nonisolated var isOnlineNow: Bool { flags.withLock { $0.online } && !NetCut.isCut }
}

enum OfflineSettings {
    static let wifiOnlyKey = "downloadWifiOnly"
    static var wifiOnly: Bool {
        get { UserDefaults.standard.bool(forKey: wifiOnlyKey) }
        set { UserDefaults.standard.set(newValue, forKey: wifiOnlyKey) }
    }
    static var policy: DownloadPolicy { DownloadPolicy(wifiOnlyFar: wifiOnly, alwaysKm: 20, maxParallel: 4, maxBytesPerMinute: 40 << 20) }
}

/// Phone-wide sizes.
func mbString(_ b: Int64) -> String { b >= 1 << 30 ? String(format: "%.2f GB", Double(b) / 1_073_741_824) : String(format: "%.1f MB", Double(b) / 1_048_576) }

// MARK: saved areas and trips

@MainActor @Observable
final class OfflineSaver {
    static let shared = OfflineSaver()
    struct Progress: Equatable { var done = 0, total = 0, bytes = 0, plannedBytes = 0, note: String? }

    private(set) var areas: [SavedArea]
    private(set) var progress: [String: Progress] = [:]
    @ObservationIgnored private let store = SavedAreaStore(file: OfflineStorage.areasFile)
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    var tileCache: TileDiskCache { TileSource.shared.cache }
    var cellCache: TileDiskCache { CellSource.sharedCache }

    private init() {
        areas = store.all
        // what was downloading when the app went away is paused, not lost: its jobs are on disk and Resume skips what is there
        for var a in areas where a.state == .downloading || a.state == .waitingForWiFi { a.state = .paused; store.upsert(a) }
        areas = store.all
    }

    var savedBytes: Int64 { tileCache.pinnedBytes + cellCache.pinnedBytes }

    /// Size and contents of what saving this box would download, for the screen to show first.
    func estimateArea(bbox: [Double]) async -> SavePlan? {
        guard let reader = TileSource.shared.remoteReader() else { return nil }
        let cells = await cellDirectory()
        return await OfflinePlanner.area(bbox: bbox, cells: cells, tileLength: { (try? await reader.tileLength(z: $0.z, x: $0.x, y: $0.y)).flatMap { $0 > 0 ? $0 : nil } })
    }

    func estimateTrip(line: [CLLocationCoordinate2D], routeCellKeys: Set<String> = []) async -> SavePlan? {
        guard let reader = TileSource.shared.remoteReader() else { return nil }
        let cells = await cellDirectory()
        return await OfflinePlanner.trip(line: line.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) }, cells: cells, routeCellKeys: routeCellKeys,
                                         tileLength: { (try? await reader.tileLength(z: $0.z, x: $0.x, y: $0.y)).flatMap { $0 > 0 ? $0 : nil } })
    }

    private func cellDirectory() async -> CellDirectory? {
        guard CellDirections.enabled, let json = try? await CellSource(cache: cellCache).archive.index() else { return nil }
        return try? CellDirectory(json: json)
    }

    @discardableResult
    func saveArea(name: String, bbox: [Double], plan: SavePlan) -> String {
        start(SavedArea(name: name, kind: .area, bbox: bbox), plan)
    }

    /// Returns when the area's download has stopped (done, paused or failed).
    func finished(_ id: String) async { await tasks[id]?.value }

    /// "Save this trip": the cells the route on screen needs are found by routing it again with the cache recording (the router's own
    /// rules decide which cells they are, however far off the line it looked), then the plan adds the basemap and the cells by the road.
    @discardableResult
    func saveTrip(name: String, line: [CLLocationCoordinate2D], request: RouteRequest?, usesCells: Bool) async -> String? {
        var keys = Set<String>()
        if usesCells, let request {
            CellDirections.shared.release()
            cellCache.startRecording()
            _ = await CellDirections.shared.route(request, cancel: nil)
            let version = CellSource.version + "/"
            keys = Set(cellCache.stopRecording().compactMap { $0.hasPrefix(version) ? String($0.dropFirst(version.count)) : nil }.filter { $0.contains("/") && $0 != "cells.json" })
        }
        guard let plan = await estimateTrip(line: line, routeCellKeys: keys) else { return nil }
        let lats = line.map(\.latitude), lons = line.map(\.longitude)
        let box = Slippy.pad([lons.min() ?? 0, lats.min() ?? 0, lons.max() ?? 0, lats.max() ?? 0], km: 3)
        var a = SavedArea(name: name, kind: .trip, bbox: box)
        a.state = .downloading
        return start(a, plan)
    }

    private func start(_ area: SavedArea, _ plan: SavePlan) -> String {
        var a = area
        let cv = CellSource.version
        a.plannedBytes = plan.totalBytes
        a.tileKeys = plan.items.filter { $0.kind == .tile }.map(\.key)
        a.cellKeys = plan.items.filter { $0.kind == .cell }.map { "\(cv)/\($0.key)" }
        a.cellSha = Dictionary(plan.items.filter { $0.kind == .cell }.map { ($0.key, $0.sha256 ?? "") }, uniquingKeysWith: { x, _ in x })
        a.cellVersion = cv
        a.state = .downloading
        if let d = try? JSONEncoder().encode(plan.items) { try? FileManager.default.createDirectory(at: OfflineStorage.root, withIntermediateDirectories: true); try? d.write(to: OfflineStorage.planFile(a.id)) }
        store.upsert(a); areas = store.all
        run(a, plan.items)
        return a.id
    }

    func resume(_ id: String) {
        guard var a = store.area(id), tasks[id] == nil, let d = try? Data(contentsOf: OfflineStorage.planFile(id)), let items = try? JSONDecoder().decode([SaveItem].self, from: d) else { return }
        a.state = .downloading; store.upsert(a); areas = store.all
        run(a, items)
    }

    func cancel(_ id: String) { tasks[id]?.cancel() }

    func delete(_ id: String) {
        tasks[id]?.cancel(); tasks[id] = nil
        let gone = store.remove(id)
        tileCache.unpin(gone.tiles); cellCache.unpin(gone.cells)
        try? FileManager.default.removeItem(at: OfflineStorage.planFile(id))
        progress[id] = nil; areas = store.all
    }

    private func run(_ area: SavedArea, _ items: [SaveItem]) {
        let id = area.id, tiles = tileCache, cells = cellCache, version = CellSource.version
        let reader = TileSource.shared.remoteReader()
        let archive = CellSource(cache: cells).archive
        let total = items.count
        progress[id] = Progress(done: 0, total: total, bytes: 0, plannedBytes: area.plannedBytes)
        let jobs: [DownloadJob] = items.map { it in
            if it.kind == .tile, let t = it.tile {
                return DownloadJob(id: it.key, bytes: it.bytes, km: it.km, have: { tiles.isPinned(it.key) }, run: {
                    guard let reader else { throw URLError(.notConnectedToInternet) }
                    let d = try await reader.tile(z: t.z, x: t.x, y: t.y) ?? Data()  // an empty value says "the basemap has no tile here"
                    guard tiles.pin(it.key, d) else { throw CocoaError(.fileWriteUnknown) }
                    return d.count
                })
            }
            let key = "\(version)/\(it.key)"
            return DownloadJob(id: key, bytes: it.bytes, km: it.km, have: { cells.isPinned(key) }, run: {
                let d = try await archive.file(it.path ?? it.key + ".cell.xz")
                guard cells.pinFromCache(key) || cells.pin(key, d) else { throw CocoaError(.fileWriteUnknown) }  // the cache may have let go of it
                return d.count
            })
        }
        let policy = OfflineSettings.policy
        tasks[id] = Task { [weak self] in
            // the index is needed offline too: pinned with the first job
            if let idx = try? await archive.index(), !idx.isEmpty { cells.pinFromCache("\(version)/cells.json") }
            let report = await OfflineDownloader.run(jobs, policy: policy, onExpensive: { NetState.shared.isExpensiveNow }, progress: { r in
                Task { @MainActor in self?.progress[id] = Progress(done: r.done + r.skipped, total: total, bytes: r.bytes, plannedBytes: area.plannedBytes) }
            })
            await MainActor.run { self?.finish(id, report, total: total) }
        }
    }

    private func finish(_ id: String, _ r: DownloadReport, total: Int) {
        tasks[id] = nil
        guard var a = store.area(id) else { return }
        a.savedBytes = Int(tileCache.pinnedBytes + cellCache.pinnedBytes)  // all saved data; per-area bytes are the plan's while complete
        let left = r.complete ? a.missing(tiles: tileCache, cells: cellCache, plan: planItems(id)).count : 0  // complete is what is on disk, not what was counted
        let complete = r.complete && left == 0
        a.state = complete ? .complete : r.cancelled ? .paused : r.deferred > 0 && r.failed == 0 ? .waitingForWiFi : .failed
        if complete { a.savedBytes = a.plannedBytes }
        store.upsert(a); areas = store.all
        progress[id] = complete ? nil : Progress(done: total - r.failed - r.deferred - left, total: total, bytes: r.bytes, plannedBytes: a.plannedBytes,
                                                   note: r.deferred > 0 ? "\(mbString(Int64(r.deferredBytes))) waits for Wi-Fi" : r.firstError.map { _ in "No connection. Resume when you are back online." })
        NSLog("OFFLINE_SAVE %@ %@ done=%d skipped=%d deferred=%d failed=%d missing=%d bytes=%d", a.name, a.state.rawValue, r.done, r.skipped, r.deferred, r.failed, left, r.bytes)
    }

    private func planItems(_ id: String) -> [SaveItem] {
        (try? Data(contentsOf: OfflineStorage.planFile(id))).flatMap { try? JSONDecoder().decode([SaveItem].self, from: $0) } ?? []
    }

    /// At launch: saves called complete whose files are not all there (an earlier build could do that) are shown as paused. The rest is
    /// downloaded at once on Wi-Fi; on a metered connection, or with none, the driver presses Resume.
    func repair() async {
        let done = store.all.filter { $0.state == .complete && $0.cellVersion == CellSource.version }  // `updateCells` is for the other versions
        guard !done.isEmpty else { return }
        let plans = Dictionary(uniqueKeysWithValues: done.map { ($0.id, planItems($0.id)) }), tiles = tileCache, cells = cellCache
        let found = await Task.detached(priority: .utility) { done.map { ($0.id, $0.missing(tiles: tiles, cells: cells, plan: plans[$0.id] ?? [])) } }.value
        for (id, items) in found where !items.isEmpty {
            guard var a = store.area(id), a.state == .complete, tasks[id] == nil else { continue }  // deleted or started again meanwhile
            let total = a.tileKeys.count + a.cellKeys.count
            cells.unpin(items.filter { $0.kind == .cell }.map { "\(CellSource.version)/\($0.key)" })  // one of the wrong size would be skipped
            a.state = .paused; store.upsert(a); areas = store.all
            let go = NetState.shared.isOnlineNow && !NetState.shared.isExpensiveNow
            NSLog("OFFLINE_REPAIR %@: %d of %d files missing, %@", a.name, items.count, total, go ? "downloading" : "paused")
            guard go else { continue }
            a.state = .downloading; store.upsert(a); areas = store.all
            run(a, items)
        }
        NSLog("OFFLINE_REPAIR checked %d saves, %d incomplete", done.count, found.filter { !$0.1.isEmpty }.count)
    }

    /// Cells saved for a version the app no longer reads: only the ones whose hash changed are fetched again.
    func updateCells(_ id: String) async {
        guard var a = store.area(id), let old = a.cellVersion, old != CellSource.version, let json = try? await CellSource(cache: cellCache).archive.index(),
              let dir = try? CellDirectory(json: json) else { return }
        let u = OfflinePlanner.cellUpdate(saved: a.cellSha, new: dir), nv = CellSource.version
        for k in u.unchanged { if let d = cellCache.get("\(old)/\(k)") { cellCache.pin("\(nv)/\(k)", d) } }
        a.cellKeys = (u.unchanged + u.changed).map { "\(nv)/\($0)" }
        a.cellSha = Dictionary((u.unchanged + u.changed).compactMap { k in dir.rows[k].map { (k, $0.sha256) } }, uniquingKeysWith: { x, _ in x })
        a.cellVersion = nv; a.state = .paused
        let still = Set(store.all.filter { $0.id != id }.flatMap(\.cellKeys))
        cellCache.unpin((u.unchanged + u.changed + u.removed).map { "\(old)/\($0)" }.filter { !still.contains($0) })
        store.upsert(a); areas = store.all
        let items = u.changed.compactMap { dir.rows[$0] }.map { SaveItem(kind: .cell, key: $0.key, tile: nil, path: $0.path, bytes: $0.size, km: 0, sha256: $0.sha256) }
        run(a, items)
    }
}

// MARK: corridor prefetch while driving (WW-9)

/// Fetches the graph cells along the route in driving order (nearest first), a few at a time and within a bytes-per-minute budget, into the
/// cell cache. On a metered connection with "Download on Wi-Fi only" on, only the first 20 km are fetched. `state` is what the driver sees.
@MainActor @Observable
final class CorridorPrefetcher {
    static let shared = CorridorPrefetcher()
    enum State: Equatable {
        case idle
        /// Fetching; `km` of the route's roads are on the phone so far, of `total`.
        case loading(km: Int, total: Int)
        case ready(total: Int)
        /// The download is over, and the roads are on the phone without a gap for `km` only.
        case partly(km: Int, total: Int)
        case waitingForWiFi(km: Int, total: Int)
        /// The connection is gone: `km` of road ahead is on the phone.
        case noSignal(km: Int, total: Int)
    }
    private(set) var state = State.idle
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private(set) var lastPlanBytes = 0
    @ObservationIgnored private(set) var lastFetchedBytes = 0
    @ObservationIgnored private(set) var lastCells = 0

    var message: String? {
        switch state {
        case .idle: return nil
        case .loading(let km, let total): return "Loading roads for the trip: \(km) of \(total) km"
        case .ready: return "Roads for the rest of this trip are on your phone"
        case .partly(let km, let total): return "Roads are on your phone for the next \(km) of \(total) km"
        case .waitingForWiFi(let km, _): return "Roads loaded for the next \(km) km. The rest waits for Wi-Fi."
        case .noSignal(let km, _): return km > 0 ? "No signal. Roads are on your phone for the next \(km) km." : "No signal and the roads ahead are not on your phone yet."
        }
    }

    func stop() { task?.cancel(); task = nil; state = .idle; CellSource.sharedCache.hold([]) }

    /// `line`: the route, `from`: how far along it the car is (km), so a reroute counts only the road still ahead.
    func start(along line: [CLLocationCoordinate2D]) {
        task?.cancel()
        guard CellDirections.enabled, line.count > 1 else { state = .idle; return }
        let pts = line.map { GeoPoint(lat: $0.latitude, lon: $0.longitude) }
        let totalKm = Int(Slippy.length(pts).rounded())
        let cache = CellSource.sharedCache, version = CellSource.version, policy = OfflineSettings.policy
        state = .loading(km: 0, total: totalKm)
        task = Task { [weak self] in
            let archive = CellSource(cache: cache).archive
            var dir: CellDirectory?
            if let json = try? await archive.index() { dir = try? CellDirectory(json: json) }
            guard let dir else {
                await MainActor.run { self?.state = .noSignal(km: 0, total: totalKm) }
                return
            }
            let cells = dir.cells(level: "local", near: pts, km: 4).sorted { $0.1 < $1.1 }
            let items = cells.map { ($0.0, Int($0.1)) }
            guard !Task.isCancelled else { return }
            cache.hold(Set(items.map { "\(version)/\($0.0.key)" } + ["\(version)/cells.json"]))  // not dropped while the trip needs them, whatever the limit
            let jobs = items.map { (row, km) in
                DownloadJob(id: row.key, bytes: row.size, km: Double(km), have: { cache.contains("\(version)/\(row.key)") },
                            run: { try await archive.file(row.path).count })
            }
            let plan = items.reduce(0) { $0 + $1.0.size }
            func covered() -> Int { items.first(where: { !cache.contains("\(version)/\($0.0.key)") })?.1 ?? totalKm }
            await MainActor.run { self?.lastPlanBytes = plan; self?.lastCells = items.count }
            let report = await OfflineDownloader.run(jobs, policy: policy, onExpensive: { NetState.shared.isExpensiveNow }, progress: { _ in
                let km = covered()
                Task { @MainActor in self?.state = .loading(km: km, total: totalKm) }
            })
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.lastFetchedBytes = report.bytes
                let km = covered()
                self.state = report.complete ? (km >= totalKm ? .ready(total: totalKm) : .partly(km: km, total: totalKm)) : report.failed > 0 ? .noSignal(km: km, total: totalKm) : .waitingForWiFi(km: km, total: totalKm)
                NSLog("CELL_PREFETCH2 %@ cells=%d fetched=%.1f MB of %.1f MB km_ready=%d/%d failed=%d deferred=%d", report.complete ? "ready" : "partial", items.count,
                      Double(report.bytes) / 1e6, Double(plan) / 1e6, km, totalKm, report.failed, report.deferred)
            }
        }
    }
}

enum OfflineText {
    static let rerouteNeedsRoads = "No signal, and a new route needs roads that are not on your phone. Keep going on the planned route; Lowbridge will find a way again when you have signal."
    static let offlineBanner = "No connection. Saved areas, places on your phone and the roads already loaded still work."
    static let searchOffline = "No connection. Only places on this phone can be searched."
}

/// Metro boxes offered on the Offline maps screen (about 60 km across), and the area around the map centre.
enum Metro {
    struct Item: Identifiable { var id: String { name }; var name: String; var bbox: [Double] }
    private static func around(_ n: String, _ lat: Double, _ lon: Double, dlat: Double = 0.27, dlon: Double = 0.33) -> Item { Item(name: n, bbox: [lon - dlon, lat - dlat, lon + dlon, lat + dlat]) }
    static let all: [Item] = [
        around("Durham and Raleigh", 35.89, -78.77, dlat: 0.3, dlon: 0.4), around("Charlotte", 35.23, -80.84), around("New York", 40.72, -73.99), around("Los Angeles", 34.05, -118.25),
        around("Chicago", 41.88, -87.63), around("Houston", 29.76, -95.37), around("Dallas and Fort Worth", 32.8, -97.05, dlat: 0.3, dlon: 0.5), around("Phoenix", 33.45, -112.07),
        around("Philadelphia", 39.95, -75.17), around("Atlanta", 33.75, -84.39), around("Seattle", 47.61, -122.33), around("Denver", 39.74, -104.99),
        around("San Francisco Bay", 37.6, -122.2, dlat: 0.4, dlon: 0.4), around("Miami", 25.78, -80.2), around("Boston", 42.36, -71.06),
    ]
    static func around(center c: CLLocationCoordinate2D, km: Double) -> [Double] { Slippy.pad([c.longitude, c.latitude, c.longitude, c.latitude], km: km) }
}

// MARK: measuring mode

/// `-offlineBench save -offlineTrip n` (or `-offlineArea n`): plans, prefetches and saves, and writes Documents/nav5-offline.json.
/// `-offlineBench check` (with `-cellNetCutFile <path>` and the file present, on a fresh launch): plans the same trip or routes inside the area
/// with no network, draws the saved tiles through the provider, and reports what the network was asked for (it must be nothing).
enum OfflineBench {
    static var mode: String? { UserDefaults.standard.string(forKey: "offlineBench") }
    static var output: URL { URL.documentsDirectory.appending(path: "nav5-offline-\(UserDefaults.standard.string(forKey: "offlineTag") ?? "run").json") }

    static func runIfRequested() {
        guard let mode else { return }
        Task { await run(mode) }
    }

    static func write(_ r: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: output, options: .atomic) }
    }

    @MainActor static func run(_ mode: String) async {
        let d = UserDefaults.standard
        var r: [String: Any] = ["mode": mode, "cut": NetCut.isCut, "cellVersion": CellSource.version, "finished": false]
        try? await Task.sleep(for: .seconds(2))
        TileSource.shared.start()
        if !NetCut.isCut { await TileSource.shared.refresh() }
        let saver = OfflineSaver.shared
        let tile = d.object(forKey: "offlineTrip") != nil ? CellBench.trips[min(max(d.integer(forKey: "offlineTrip"), 0), CellBench.trips.count - 1)] : nil
        let metro = d.object(forKey: "offlineArea") != nil ? Metro.all[min(max(d.integer(forKey: "offlineArea"), 0), Metro.all.count - 1)] : nil
        func request(_ o: Coordinate, _ dd: Coordinate) -> RouteRequest {
            var q = RouteRequest(origin: o, destination: dd); q.options = RouteOptions(); q.options?.lane_corridors = true; return q
        }
        func lineOf(_ resp: RouteResponse) -> [CLLocationCoordinate2D] { (resp.route?.geometry.coordinates ?? []).map { .init(latitude: $0[1], longitude: $0[0]) } }
        func outcome(_ o: CellDirections.Outcome) -> (String, RouteResponse?) {
            switch o {
            case .answer(let a, _): return ("ok", a)
            case .refused(let c, _): return ("refused:\(c)", nil)
            case .offline: return ("offline", nil)
            case .cancelled: return ("cancelled", nil)
            }
        }
        if mode == "save", let t = tile {
            r["trip"] = t.name
            let q = request(t.o, t.d)
            var t0 = Date()
            let (oc, resp) = outcome(await CellDirections.shared.route(q, cancel: nil))
            r["route"] = oc; r["route_s"] = Date().timeIntervalSince(t0)
            guard let resp, let route = resp.route else { write(r); return }
            let line = lineOf(resp)
            r["route_km"] = route.distance_m / 1000
            // WW-9: the corridor prefetch alone
            CellSource.sharedCache.startRecording(); _ = CellSource.sharedCache.stopRecording()
            t0 = Date()
            CorridorPrefetcher.shared.start(along: line)
            while case .loading = CorridorPrefetcher.shared.state { try? await Task.sleep(for: .milliseconds(200)) }
            r["prefetch_s"] = Date().timeIntervalSince(t0); r["prefetch_state"] = "\(CorridorPrefetcher.shared.state)"
            r["prefetch_plan_mb"] = Double(CorridorPrefetcher.shared.lastPlanBytes) / 1e6
            r["prefetch_fetched_mb"] = Double(CorridorPrefetcher.shared.lastFetchedBytes) / 1e6
            r["prefetch_cells"] = CorridorPrefetcher.shared.lastCells
            // WW-14: save this trip
            t0 = Date()
            let before = saver.savedBytes
            if let id = await saver.saveTrip(name: t.name, line: line, request: q, usesCells: true) {
                await saver.finished(id)
                let a = saver.areas.first { $0.id == id }
                r["saved_state"] = a?.state.rawValue; r["saved_planned_mb"] = Double(a?.plannedBytes ?? 0) / 1e6
                r["saved_tiles"] = a?.tileKeys.count; r["saved_cells"] = a?.cellKeys.count
            }
            r["save_s"] = Date().timeIntervalSince(t0)
            r["pinned_tile_mb"] = Double(saver.tileCache.pinnedBytes) / 1e6; r["pinned_cell_mb"] = Double(saver.cellCache.pinnedBytes) / 1e6
            r["pinned_added_mb"] = Double(saver.savedBytes - before) / 1e6
        } else if mode == "guard", let t = tile {
            // WW-9: the cellular guard. Route, empty the road cache (saved areas stay), then prefetch with "Wi-Fi only" on and every connection counted as cellular.
            r["trip"] = t.name; r["wifiOnly"] = OfflineSettings.wifiOnly; r["forceCellular"] = NetState.forceCellular
            let (oc, resp) = outcome(await CellDirections.shared.route(request(t.o, t.d), cancel: nil))
            r["route"] = oc
            guard let resp, let route = resp.route else { write(r); return }
            CellDirections.shared.release(); CellSource.sharedCache.clear()
            let line = lineOf(resp)
            let t0 = Date()
            CorridorPrefetcher.shared.start(along: line)
            while case .loading = CorridorPrefetcher.shared.state { try? await Task.sleep(for: .milliseconds(200)) }
            r["route_km"] = route.distance_m / 1000; r["prefetch_s"] = Date().timeIntervalSince(t0)
            r["prefetch_state"] = "\(CorridorPrefetcher.shared.state)"; r["prefetch_message"] = CorridorPrefetcher.shared.message ?? ""
            r["prefetch_plan_mb"] = Double(CorridorPrefetcher.shared.lastPlanBytes) / 1e6; r["prefetch_fetched_mb"] = Double(CorridorPrefetcher.shared.lastFetchedBytes) / 1e6
            r["prefetch_cells"] = CorridorPrefetcher.shared.lastCells
        } else if mode == "save", let m = metro {
            r["area"] = m.name
            let t0 = Date()
            guard let plan = await saver.estimateArea(bbox: m.bbox) else { r["error"] = "no plan"; write(r); return }
            r["estimate_s"] = Date().timeIntervalSince(t0)
            r["plan_tile_mb"] = Double(plan.tileBytes) / 1e6; r["plan_cell_mb"] = Double(plan.cellBytes) / 1e6
            r["plan_tiles"] = plan.tileCount; r["plan_cells"] = plan.cellCount
            let t1 = Date()
            let id = saver.saveArea(name: m.name, bbox: m.bbox, plan: plan)
            await saver.finished(id)
            r["save_s"] = Date().timeIntervalSince(t1); r["saved_state"] = saver.areas.first { $0.id == id }?.state.rawValue
            r["pinned_tile_mb"] = Double(saver.tileCache.pinnedBytes) / 1e6; r["pinned_cell_mb"] = Double(saver.cellCache.pinnedBytes) / 1e6
        } else if mode == "check" {
            let blockedBefore = NetCut.blockedReads
            var checks: [[String: Any]] = []
            if let t = tile {
                let q = request(t.o, t.d)
                let t0 = Date()
                let (oc, resp) = outcome(await CellDirections.shared.route(q, cancel: nil))
                checks.append(["what": "plan trip", "outcome": oc, "seconds": Date().timeIntervalSince(t0), "km": (resp?.route?.distance_m ?? 0) / 1000])
                if let resp {  // a reroute from a point 1.5 km along the route, as guidance does after a missed turn
                    let line = lineOf(resp)
                    if line.count > 40, let p = line[safe: line.count / 3] {
                        var q2 = q; q2.origin = Coordinate(lat: p.latitude + 0.004, lon: p.longitude + 0.004)
                        let t1 = Date()
                        let (o2, _) = outcome(await CellDirections.shared.route(q2, reroute: true, cancel: nil))
                        checks.append(["what": "reroute off the route", "outcome": o2, "seconds": Date().timeIntervalSince(t1)])
                    }
                }
            }
            if let m = metro {
                // routes between points inside the saved box (middle 80%), offline
                let w = m.bbox[2] - m.bbox[0], h = m.bbox[3] - m.bbox[1]
                var rng = SystemRandomNumberGenerator()
                var ok = 0, outcomes: [String: Int] = [:]
                let n = d.integer(forKey: "offlinePairs") == 0 ? 8 : d.integer(forKey: "offlinePairs")
                for _ in 0..<n {
                    func pt() -> Coordinate { Coordinate(lat: m.bbox[1] + h * Double.random(in: 0.1...0.9, using: &rng), lon: m.bbox[0] + w * Double.random(in: 0.1...0.9, using: &rng)) }
                    let (oc, _) = outcome(await CellDirections.shared.route(request(pt(), pt()), cancel: nil))
                    outcomes[oc, default: 0] += 1; if oc == "ok" { ok += 1 }
                }
                checks.append(["what": "routes inside the area", "pairs": n, "ok": ok, "outcomes": outcomes])
            }
            // draw: every pinned tile through the provider, as the map would ask for them
            let provider = TileSource.shared.provider
            await provider.resetStats()
            let v = TileSource.shared.version
            let keys = saver.tileCache.pinnedKeys.filter { $0.hasPrefix("t/") }.sorted()
            for k in keys {
                let p = k.split(separator: "/")
                _ = await provider.tile(version: v, z: Int(p[1])!, x: Int(p[2])!, y: Int(p[3])!)
            }
            let st = await provider.stats
            checks.append(["what": "draw saved tiles", "asked": keys.count, "pinned": st.pinned, "empty": st.empty, "network": st.network, "failed": st.failed, "cache": st.cache])
            r["checks"] = checks
            r["blocked_network_reads"] = NetCut.blockedReads - blockedBefore
            r["blocked_by"] = NetCut.blockedBy
        }
        r["finished"] = true
        write(r)
        NSLog("OFFLINE_BENCH %@", String(data: (try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "")
    }
}

private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
