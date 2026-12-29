import Foundation

/// The saved drives: one small JSON file each in a folder of their own, on this device only. The folder is left out of iCloud
/// and computer backups, like the app's other location data. The drive in progress is `current.recording` beside them.
public struct DriveFiles: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    private var currentURL: URL { folder.appending(path: "current.recording") }
    private func url(_ id: String) -> URL { folder.appending(path: "\(id).json") }

    /// Made on the first write, and flagged then: files inside an excluded folder are excluded with it.
    private func makeFolder() {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        var u = folder; try? u.setResourceValues(v)
    }

    /// Newest first. A file that cannot be read is skipped, not removed.
    public func all() -> [DriveRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let decoder = JSONDecoder()
        return names.filter { $0.hasSuffix(".json") }
            .compactMap { n in (try? Data(contentsOf: folder.appending(path: n))).flatMap { try? decoder.decode(DriveRecord.self, from: $0) } }
            .filter { $0.version == 1 }
            .sorted { $0.start > $1.start }
    }

    @discardableResult public func save(_ r: DriveRecord) -> Bool {
        makeFolder()
        return (try? JSONEncoder().encode(r).write(to: url(r.id), options: .atomic)) != nil
    }

    public func delete(_ id: String) { try? FileManager.default.removeItem(at: url(id)) }
    public func deleteAll() { try? FileManager.default.removeItem(at: folder) }

    public func saveCurrent(_ r: DriveRecorder) {
        guard r.isRecording else { return clearCurrent() }
        makeFolder()
        try? JSONEncoder().encode(r).write(to: currentURL, options: .atomic)
    }
    public func loadCurrent() -> DriveRecorder? { (try? Data(contentsOf: currentURL)).flatMap { try? JSONDecoder().decode(DriveRecorder.self, from: $0) } }
    public func clearCurrent() { try? FileManager.default.removeItem(at: currentURL) }
}
