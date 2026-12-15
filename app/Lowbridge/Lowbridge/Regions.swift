import Foundation
import LowbridgeRegions
import Observation
import os
import UIKit

let regionLog = Logger(subsystem: "app.lowbridge", category: "regions")

extension Notification.Name {
    static let regionsChanged = Notification.Name("app.lowbridge.regionsChanged")
    /// The map's tiles are about to be replaced or deleted: drop every MapLibre view on them (the phone's map is removed by SwiftUI, CarPlay listens).
    static let mapDataClosing = Notification.Name("app.lowbridge.mapDataClosing")
    static let mapDataOpened = Notification.Name("app.lowbridge.mapDataOpened")
}

/// MapLibre keeps what it read from a PMTiles file (header, directories) in memory, keyed by the file's URL, for the life of
/// the process. After an update the same path holds a different file, so the style opens the tiles through a symlink in
/// Caches whose name carries a generation that changes with every region change: a new URL, so nothing stale is reused.
enum TileAlias {
    private static let generation = OSAllocatedUnfairLock(initialState: 0)

    /// Call once the old files are closed.
    static func bump() {
        generation.withLock { $0 += 1 }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: URL.cachesDirectory.path)) ?? []
        for n in names where n.hasPrefix("tiles-g") { try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: n)) }
    }

    static func url(for file: URL) -> URL {
        let alias = URL.cachesDirectory.appending(path: "tiles-g\(generation.withLock { $0 })-" + file.lastPathComponent)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: alias.path)) != file.path {
            try? FileManager.default.removeItem(at: alias)
            try? FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file)
        }
        return alias
    }
}

/// Map tiles and terrain as a data consumer (#133): while closed the phone shows an "updating" state in place of the
/// map, so no MLNMapView keeps `nc.pmtiles` open; reopening builds a new map on whatever the active region has
/// (or the "no map" screen when it has nothing).
@MainActor @Observable
final class MapData: RegionDataConsumer {
    static let shared = MapData()
    private(set) var open = true
    nonisolated var consumerName: String { "tiles" }

    func close() async {
        open = false
        NotificationCenter.default.post(name: .mapDataClosing, object: nil)
        try? await Task.sleep(for: .milliseconds(400))  // SwiftUI removes the MLNMapView; MapLibre's tile threads let go of the files
    }

    func reopen() async {
        TileAlias.bump()
        open = true
        NotificationCenter.default.post(name: .mapDataOpened, object: nil)
    }
}

/// The search index as a data consumer: closing releases the SQLite handle, the next search (or `reopen`) opens the new file.
@MainActor
final class SearchData: RegionDataConsumer {
    static let shared = SearchData()
    nonisolated var consumerName: String { "search" }
    func close() async { await PlaceSearch.shared.close() }
    func reopen() async { await PlaceSearch.shared.warm() }
}

/// The route engine as a data consumer: closing clears the route in progress and drops the engine, matcher and
/// everything else holding the mapped graph; reopening loads the active region's graph (or shows "missing").
extension RouteModel: RegionDataConsumer {
    nonisolated var consumerName: String { "engine" }
    func close() async { await closeEngine() }
    func reopen() async { await reopenEngine() }
}

/// Counts delegate work that has been received but not finished, so the system's completion handler waits for it.
final class Inflight: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func begin() { lock.withLock { n += 1 } }
    func end() { lock.withLock { n -= 1 } }
    var count: Int { lock.withLock { n } }
}

/// Where the app's data files are: the active region's, else the flat files in Documents (LB-055).
enum DataFiles {
    /// First use runs the one-time move of the flat files from before regions into a region folder (#134).
    static let paths: RegionPaths = {
        let p = RegionPaths(documents: .documentsDirectory)
        switch (try? p.migrateLegacy()) ?? .none {
        case .none: break
        case .migrated(let id, let n, let bytes): print("REGIONS migrated \(n) flat Documents files (\(bytes / 1_000_000) MB) into regions/\(id)")
        case .removed(let n, let bytes): print("REGIONS removed \(n) flat Documents duplicates (\(bytes / 1_000_000) MB) of installed regions")
        }
        return p
    }()
    static func url(_ role: FileRole) -> URL { paths.url(role, active: UserDefaults.standard.string(forKey: "activeRegion")) }
}

/// Region list, downloads (background URLSession, sequential files, resume data on cancel or failure) and installs.
@MainActor @Observable
final class RegionManager: NSObject {
    static let shared = RegionManager()
    private(set) var manifest: RegionManifest?
    private(set) var installed: [String: Region] = [:]
    private(set) var transfers: [String: Transfer] = [:]
    private(set) var note: String?
    var manifestURL: URL? { UserDefaults.standard.string(forKey: "regionManifestURL").flatMap { URL(string: $0) } }

    private let paths = DataFiles.paths
    static let sessionID = "app.lowbridge.regions"
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    /// Region and manifest URL of each download in progress; also saved in its staging folder so a download that
    /// finishes while the app is suspended or relaunched by the system can still be verified and installed (#132).
    @ObservationIgnored private var contexts: [String: StagedDownload] = [:]
    @ObservationIgnored private lazy var session = URLSession(configuration: .background(withIdentifier: RegionManager.sessionID), delegate: self, delegateQueue: nil)
    @ObservationIgnored private lazy var reloader: RegionReloader = {
        let r = RegionReloader([RouteModel.shared, SearchData.shared, MapData.shared])
        r.onStep = { regionLog.notice("reload: \($0, privacy: .public)") }
        return r
    }()
    private nonisolated let inflight = Inflight()
    @ObservationIgnored private var backgroundCompletion: (() -> Void)?
    @ObservationIgnored private var eventsFinished = false

    /// Regions to list: the manifest's, then installed ones it does not offer.
    var rows: [Region] { (manifest?.regions ?? []) + installed.values.filter { i in !(manifest?.regions.contains { $0.id == i.id } ?? false) }.sorted { $0.id < $1.id } }
    func available(_ id: String) -> Region? { manifest?.regions.first { $0.id == id } }
    func status(_ r: Region) -> RegionStatus { .of(available: available(r.id), installed: installed[r.id], transfer: transfers[r.id]) }

    func refresh() async {
        installed = Dictionary(uniqueKeysWithValues: paths.installedIDs().compactMap { id in paths.installed(id).map { (id, $0) } })
        for id in paths.stagedIDs() where transfers[id] == nil {  // an earlier launch left a partial download
            transfers[id] = Transfer(.paused, done: stagedBytes(id), total: paths.stagedDownload(id)?.fetchBytes ?? available(id)?.downloadSize ?? 0)
        }
        guard let url = manifestURL else { manifest = nil; note = "No manifest URL set: nothing to download."; return }
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw URLError(.badServerResponse) }
            manifest = try RegionManifest.decode(data)
            note = nil
            for (id, t) in transfers where t.total == 0 { transfers[id]?.total = paths.stagedDownload(id)?.fetchBytes ?? available(id)?.downloadSize ?? 0 }
        } catch { manifest = nil; note = "Could not load the manifest: \(error.localizedDescription)" }
    }

    /// Bytes downloaded so far: finished files in staging (compressed files count as the compressed bytes fetched, #183), without the ones linked from the installed version (#135).
    private func stagedBytes(_ id: String) -> Int64 { paths.downloadedBytes(id, reused: context(id)?.reused ?? [], region: context(id)?.region) }

    // MARK: actions

    /// What an update of `r` would fetch, from the installed version's recorded hashes: nil unless some file can be reused (#135).
    func updatePlan(_ r: Region) -> UpdatePlan? {
        let plan = UpdatePlan.make(new: r, installed: installed[r.id])
        return plan.reuse.isEmpty ? nil : plan
    }

    func download(_ r: Region) {
        guard tasks[r.id] == nil, transfers[r.id]?.phase != .verifying else { return }
        guard let manifestURL else { transfers[r.id] = .failed(URLError(.badURL), total: r.downloadSize); return }
        try? paths.prepareRoot()
        var ctx = paths.stagedDownload(r.id).flatMap { $0.region == r ? $0 : nil } ?? StagedDownload(region: r, manifestURL: manifestURL)
        ctx.manifestURL = manifestURL
        contexts[r.id] = ctx
        try? paths.saveStaged(ctx)
        guard let plan = updatePlan(r) else {
            transfers[r.id] = Transfer(.downloading, done: stagedBytes(r.id), total: r.downloadSize)
            return next(r)
        }
        // Unchanged files are linked from the installed version first. Hashing them takes seconds and the phase set
        // here keeps a second tap from starting another download meanwhile.
        transfers[r.id] = Transfer(.verifying, done: 0, total: plan.fetchBytes)
        let paths = paths
        Task.detached {
            let names = paths.stageReusable(plan, region: r.id)
            await MainActor.run {
                guard self.transfers[r.id]?.phase == .verifying else { return }  // discarded meanwhile
                var ctx = self.contexts[r.id] ?? ctx
                ctx.reused = names
                self.contexts[r.id] = ctx
                try? paths.saveStaged(ctx)
                let skipped = plan.reuse.filter { !names.contains($0.new.name) }.map(\.new.name)
                regionLog.notice("update \(r.id, privacy: .public): reusing \(names.count) files (\(plan.reuseBytes) bytes) from the installed version, fetching \(ctx.fetchBytes) bytes; not reusable: \(skipped.joined(separator: ","), privacy: .public)")
                self.transfers[r.id] = Transfer(.downloading, done: self.stagedBytes(r.id), total: ctx.fetchBytes)
                self.next(r)
            }
        }
    }

    /// Stops the transfer but keeps what is done: verified files stay, the current file's resume data is saved.
    func cancel(_ id: String) {
        guard let task = tasks.removeValue(forKey: id) else { return }
        let resume = paths.staging(id).appending(path: (task.taskDescription ?? "").components(separatedBy: "|").last! + ".resume")
        transfers[id]?.phase = .paused
        task.cancel(byProducingResumeData: { data in if let data { try? data.write(to: resume) } })
    }

    /// Drops a partial download.
    func discard(_ id: String) { try? FileManager.default.removeItem(at: paths.staging(id)); transfers[id] = nil; contexts[id] = nil }

    /// Stop users of the files, remove the folder, reopen: the app keeps working without a restart (#133).
    func delete(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        contexts[id] = nil
        let paths = paths
        Task {
            do {
                try await reloader.change {
                    try await Task.detached { try paths.delete(id) }.value
                    installed[id] = nil; transfers[id] = nil
                    if UserDefaults.standard.string(forKey: "activeRegion") == id { UserDefaults.standard.removeObject(forKey: "activeRegion") }
                }
            } catch { note = "Could not delete \(id): \(error.localizedDescription)" }
            regionLog.notice("deleted region \(id, privacy: .public)")
            NotificationCenter.default.post(name: .regionsChanged, object: nil)
        }
    }

    // MARK: background session (#132)

    /// Called at launch: creating the session by its identifier reconnects it, so downloads that finished while the
    /// app was not running deliver their delegate callbacks, and downloads still running are picked up again.
    func reconnect() {
        session.getAllTasks { tasks in
            let downloads = tasks.compactMap { $0 as? URLSessionDownloadTask }
            Task { @MainActor in self.adopt(downloads) }
        }
    }

    private func adopt(_ downloads: [URLSessionDownloadTask]) {
        for t in downloads {
            guard let (id, name) = parts(t), let ctx = context(id) else { t.cancel(); continue }  // nothing to finish it with
            guard tasks[id] == nil else { continue }
            tasks[id] = t
            transfers[id] = Transfer(.downloading, done: stagedBytes(id), total: ctx.fetchBytes)
            regionLog.notice("reconnected \(id, privacy: .public)/\(name, privacy: .public) state=\(t.state.rawValue)")
        }
    }

    /// `application(_:handleEventsForBackgroundURLSession:completionHandler:)`: keep the handler and call it, on the
    /// main queue, once the session has delivered its events (`urlSessionDidFinishEvents`) and all the work they
    /// started (verify, stage, commit, reload) has finished.
    func handleBackgroundEvents(_ identifier: String, _ completion: @escaping () -> Void) {
        guard identifier == Self.sessionID else { return completion() }
        regionLog.notice("handleEventsForBackgroundURLSession \(identifier, privacy: .public)")
        backgroundCompletion = completion
        eventsFinished = false
        reconnect()
    }

    /// Verifying and installing 800 MB takes seconds, longer than the app may run once the system has woken it for a
    /// download event: ask for background time until the work is done.
    private func startBackgroundTask() -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: "app.lowbridge.regions.install") { regionLog.error("background time expired during install") }
    }

    private func beginWork() { inflight.begin() }
    private func endWork() { inflight.end(); settle() }

    private func settle() {
        guard eventsFinished, inflight.count == 0, let done = backgroundCompletion else { return }
        backgroundCompletion = nil; eventsFinished = false
        regionLog.notice("background events handled, calling completion handler")
        done()
    }

    /// The download context: in memory, else the record in the staging folder.
    private func context(_ id: String) -> StagedDownload? {
        if let c = contexts[id] { return c }
        guard let c = paths.stagedDownload(id) else { return nil }
        contexts[id] = c
        return c
    }

    // MARK: downloading

    private func next(_ r: Region) {
        let dir = paths.staging(r.id)
        guard let file = r.files.first(where: { !FileManager.default.fileExists(atPath: dir.appending(path: $0.name).path) }) else { return finish(r) }
        guard let ctx = context(r.id), let url = RegionManifest.url(of: file, manifest: ctx.manifestURL) else { return fail(r.id, "bad file URL") }
        let resume = dir.appending(path: file.name + ".resume")
        let task: URLSessionDownloadTask
        if let data = try? Data(contentsOf: resume) { task = session.downloadTask(withResumeData: data); try? FileManager.default.removeItem(at: resume) }
        else { task = session.downloadTask(with: url) }
        task.taskDescription = "\(r.id)|\(file.name)"
        tasks[r.id] = task
        regionLog.notice("start \(r.id, privacy: .public)/\(file.name, privacy: .public)")
        task.resume()
    }

    private func fail(_ id: String, _ why: String) { tasks[id] = nil; transfers[id]?.phase = .failed(why) }

    /// All files are staged: verify them (consumers still open, hashing takes seconds), then close, swap, reopen.
    private func finish(_ r: Region) {
        let reused = context(r.id)?.reused ?? []
        if transfers[r.id] == nil { transfers[r.id] = Transfer(.verifying, done: r.fetchBytes(reusing: reused), total: r.fetchBytes(reusing: reused)) }
        transfers[r.id]?.phase = .verifying
        beginWork()
        let paths = paths, bg = startBackgroundTask()
        let r = r.recording(reused: reused)  // installed.json says which files this update took from the previous version
        Task {
            defer { endWork(); UIApplication.shared.endBackgroundTask(bg) }
            do { try await Task.detached { try paths.verifyStaged(r) }.value } catch { fail(r.id, error.localizedDescription); return }
            do {
                try await reloader.change {
                    try await Task.detached { try paths.install(r) }.value
                    UserDefaults.standard.set(r.id, forKey: "activeRegion")
                }
            } catch { fail(r.id, "install failed: \(error.localizedDescription)"); return }
            transfers[r.id] = nil
            contexts[r.id] = nil
            installed[r.id] = r
            if let u = r.update {
                regionLog.notice("installed \(r.id, privacy: .public) \(r.dataVersion, privacy: .public): reused \(u.reused.count) files (\(u.reusedBytes) bytes), downloaded \(u.downloadedBytes) bytes")
            } else { regionLog.notice("installed \(r.id, privacy: .public) \(r.dataVersion, privacy: .public)") }
            NotificationCenter.default.post(name: .regionsChanged, object: nil)
        }
    }

    /// A file arrived in `part`: check size and sha256 against the manifest, then keep it under its name.
    private func verified(_ id: String, _ name: String) {
        guard let r = context(id)?.region, let file = r.files.first(where: { $0.name == name }) else {
            regionLog.error("file \(name, privacy: .public) of \(id, privacy: .public) arrived with no download record; ignored")
            return
        }
        let paths = paths, part = paths.staging(id).appending(path: name + ".part")
        tasks[id] = nil
        if transfers[id] == nil { transfers[id] = Transfer(.verifying, done: stagedBytes(id), total: context(id)?.fetchBytes ?? r.downloadSize) }
        transfers[id]?.phase = .verifying
        beginWork()
        let bg = startBackgroundTask()
        Task.detached {
            let t0 = Date()
            let result = Result { try paths.accept(part: part, as: file, region: id) }
            let seconds = Date().timeIntervalSince(t0)
            await MainActor.run {
                defer { UIApplication.shared.endBackgroundTask(bg) }
                switch result {
                case .success:
                    self.transfers[id]?.phase = .downloading
                    // A compressed file was also decompressed (streamed to disk) inside accept: its time is in the log.
                    let how = file.isCompressed ? "decompressed \(file.transferSize) -> \(file.size) bytes, " : ""
                    regionLog.notice("verified \(id, privacy: .public)/\(name, privacy: .public): \(how, privacy: .public)\(String(format: "%.2f", seconds), privacy: .public) s")
                    self.next(r)
                case .failure(let error): self.fail(id, error.localizedDescription)
                }
                self.endWork()
            }
        }
    }
}

extension RegionManager: URLSessionDownloadDelegate {
    private nonisolated func parts(_ t: URLSessionTask) -> (id: String, name: String)? {
        let p = (t.taskDescription ?? "").components(separatedBy: "|")
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    nonisolated func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite _: Int64) {
        guard let (id, _) = parts(t) else { return }
        Task { @MainActor in
            guard tasks[id] === t else { return }
            transfers[id]?.done = stagedBytes(id) + w
        }
    }

    /// Runs `work` on the main actor, counted as in flight from this call (on the delegate queue) until it has run.
    private nonisolated func hop(_ work: @escaping @MainActor () -> Void) {
        inflight.begin()
        Task { @MainActor in work(); endWork() }
    }

    nonisolated func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo tmp: URL) {
        guard let (id, name) = parts(t) else { return }
        regionLog.notice("finished downloading \(id, privacy: .public)/\(name, privacy: .public)")
        if let h = t.response as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            hop { self.fail(id, "server answered \(h.statusCode)") }; return
        }
        // The temp file goes away when this returns: move it into staging now, check it afterwards.
        let part = DataFiles.paths.staging(id).appending(path: name + ".part")
        try? FileManager.default.removeItem(at: part)
        do { try FileManager.default.moveItem(at: tmp, to: part) } catch { hop { self.fail(id, "\(error)") }; return }
        hop { self.verified(id, name) }
    }

    nonisolated func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let (id, name) = parts(t), (error as NSError).code != NSURLErrorCancelled else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        hop {
            if let resume { try? resume.write(to: DataFiles.paths.staging(id).appending(path: name + ".resume")) }
            self.fail(id, error.localizedDescription)
        }
    }

    /// Every event the system held for the app while it was not running has been delivered.
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        hop { self.eventsFinished = self.backgroundCompletion != nil }
    }
}
