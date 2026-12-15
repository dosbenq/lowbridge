import Foundation
import LowbridgeRegions
import Observation

extension Notification.Name { static let regionsChanged = Notification.Name("app.lowbridge.regionsChanged") }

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
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private lazy var session = URLSession(configuration: .background(withIdentifier: "app.lowbridge.regions"), delegate: self, delegateQueue: nil)

    /// Regions to list: the manifest's, then installed ones it does not offer.
    var rows: [Region] { (manifest?.regions ?? []) + installed.values.filter { i in !(manifest?.regions.contains { $0.id == i.id } ?? false) }.sorted { $0.id < $1.id } }
    func available(_ id: String) -> Region? { manifest?.regions.first { $0.id == id } }
    func status(_ r: Region) -> RegionStatus { .of(available: available(r.id), installed: installed[r.id], transfer: transfers[r.id]) }

    func refresh() async {
        installed = Dictionary(uniqueKeysWithValues: paths.installedIDs().compactMap { id in paths.installed(id).map { (id, $0) } })
        for id in paths.stagedIDs() where transfers[id] == nil {  // an earlier launch left a partial download
            transfers[id] = Transfer(.paused, done: stagedBytes(id), total: available(id)?.size ?? 0)
        }
        guard let url = manifestURL else { manifest = nil; note = "No manifest URL set: nothing to download."; return }
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw URLError(.badServerResponse) }
            manifest = try RegionManifest.decode(data)
            note = nil
            for (id, t) in transfers where t.total == 0 { transfers[id]?.total = available(id)?.size ?? 0 }
        } catch { manifest = nil; note = "Could not load the manifest: \(error.localizedDescription)" }
    }

    private func stagedBytes(_ id: String) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: paths.staging(id), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { !["resume", "part"].contains($0.pathExtension) }.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: actions

    func download(_ r: Region) {
        guard tasks[r.id] == nil, transfers[r.id]?.phase != .verifying else { return }
        try? paths.prepareRoot()
        try? FileManager.default.createDirectory(at: paths.staging(r.id), withIntermediateDirectories: true)
        transfers[r.id] = Transfer(.downloading, done: stagedBytes(r.id), total: r.size)
        next(r)
    }

    /// Stops the transfer but keeps what is done: verified files stay, the current file's resume data is saved.
    func cancel(_ id: String) {
        guard let task = tasks.removeValue(forKey: id) else { return }
        let resume = paths.staging(id).appending(path: (task.taskDescription ?? "").components(separatedBy: "|").last! + ".resume")
        transfers[id]?.phase = .paused
        task.cancel(byProducingResumeData: { data in if let data { try? data.write(to: resume) } })
    }

    /// Drops a partial download.
    func discard(_ id: String) { try? FileManager.default.removeItem(at: paths.staging(id)); transfers[id] = nil }

    func delete(_ id: String) {
        try? paths.delete(id)
        installed[id] = nil; transfers[id] = nil
        if UserDefaults.standard.string(forKey: "activeRegion") == id { UserDefaults.standard.removeObject(forKey: "activeRegion") }
        NotificationCenter.default.post(name: .regionsChanged, object: nil)
    }

    // MARK: downloading

    private func next(_ r: Region) {
        let dir = paths.staging(r.id)
        guard let file = r.files.first(where: { !FileManager.default.fileExists(atPath: dir.appending(path: $0.name).path) }) else { return finish(r) }
        guard let manifestURL, let url = RegionManifest.url(of: file, manifest: manifestURL) else { return fail(r.id, "bad file URL") }
        let resume = dir.appending(path: file.name + ".resume")
        let task: URLSessionDownloadTask
        if let data = try? Data(contentsOf: resume) { task = session.downloadTask(withResumeData: data); try? FileManager.default.removeItem(at: resume) }
        else { task = session.downloadTask(with: url) }
        task.taskDescription = "\(r.id)|\(file.name)"
        tasks[r.id] = task
        task.resume()
    }

    private func fail(_ id: String, _ why: String) { tasks[id] = nil; transfers[id]?.phase = .failed(why) }

    private func finish(_ r: Region) {
        transfers[r.id]?.phase = .verifying
        let paths = paths
        Task.detached {
            do { try paths.commit(r) } catch { await self.fail(r.id, error is VerifyFailure ? error.localizedDescription : "install failed: \(error.localizedDescription)"); return }
            await MainActor.run {
                self.transfers[r.id] = nil
                self.installed[r.id] = r
                UserDefaults.standard.set(r.id, forKey: "activeRegion")
                NotificationCenter.default.post(name: .regionsChanged, object: nil)
            }
        }
    }

    /// A file arrived in `part`: check size and sha256 against the manifest, then keep it under its name.
    private func verified(_ id: String, _ name: String) {
        guard let r = available(id) ?? installed[id], let file = r.files.first(where: { $0.name == name }), transfers[id] != nil else { return }
        let paths = paths, part = paths.staging(id).appending(path: name + ".part")
        tasks[id] = nil
        transfers[id]?.phase = .verifying
        Task.detached {
            let result = Result { try paths.accept(part: part, as: file, region: id) }
            await MainActor.run {
                switch result {
                case .success: self.transfers[id]?.phase = .downloading; self.next(r)
                case .failure(let error): self.fail(id, error.localizedDescription)
                }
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

    nonisolated func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo tmp: URL) {
        guard let (id, name) = parts(t) else { return }
        if let h = t.response as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            Task { @MainActor in fail(id, "server answered \(h.statusCode)") }; return
        }
        // The temp file goes away when this returns: move it into staging now, check it afterwards.
        let part = DataFiles.paths.staging(id).appending(path: name + ".part")
        try? FileManager.default.removeItem(at: part)
        do { try FileManager.default.moveItem(at: tmp, to: part) } catch { Task { @MainActor in fail(id, "\(error)") }; return }
        Task { @MainActor in verified(id, name) }
    }

    nonisolated func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let (id, name) = parts(t), (error as NSError).code != NSURLErrorCancelled else { return }
        let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in
            if let resume { try? resume.write(to: DataFiles.paths.staging(id).appending(path: name + ".resume")) }
            fail(id, error.localizedDescription)
        }
    }
}
