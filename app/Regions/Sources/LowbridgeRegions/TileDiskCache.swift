import Foundation

/// WW-2: the on-phone cache of streamed map pieces (tiles and PMTiles directories), one file per key, with a size cap and
/// least-recently-used eviction. Keys are `/`-separated paths such as `20261215/14/4601/6434`; the first component is the
/// data version, so a new version can drop the old one in one call (`remove(version:)`).
///
/// Recency is kept in memory and written back to the file's modification date at most every 10 minutes, so it survives a
/// relaunch without a disk write per tile. The index is built on first use by listing the directory.
public final class TileDiskCache: @unchecked Sendable {
    public static let defaultLimit: Int64 = 500 << 20

    private let root: URL
    public var directoryURL: URL { root }
    private let lock = NSLock()
    private var index: [String: Entry]?
    private var total: Int64 = 0
    private var clock: UInt64 = 0
    private var limit: Int64
    private struct Entry { var size: Int64; var used: UInt64; var written: Date }

    public init(directory: URL, limitBytes: Int64 = TileDiskCache.defaultLimit) {
        root = directory
        limit = limitBytes
    }

    public var limitBytes: Int64 {
        get { lock.withLock { limit } }
        set { lock.withLock { limit = max(0, newValue); load(); evict() } }
    }

    public var totalBytes: Int64 { lock.withLock { load(); return total } }
    public var count: Int { lock.withLock { load(); return index!.count } }

    public func get(_ key: String) -> Data? {
        lock.lock()
        load()
        guard var e = index![key] else { lock.unlock(); return nil }
        clock += 1; e.used = clock
        let stale = Date().timeIntervalSince(e.written) > 600
        if stale { e.written = Date() }
        index![key] = e
        lock.unlock()
        let url = file(key)
        guard let d = try? Data(contentsOf: url) else {  // deleted behind our back: forget it
            lock.withLock { if let gone = index?.removeValue(forKey: key) { total -= gone.size } }
            return nil
        }
        if stale { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path) }
        return d
    }

    public func put(_ key: String, _ data: Data) {
        guard Int64(data.count) <= max(limitBytes, 1) else { return }
        let url = file(key)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { return }
        lock.withLock {
            load()
            clock += 1
            if let old = index![key] { total -= old.size }
            index![key] = Entry(size: Int64(data.count), used: clock, written: Date())
            total += Int64(data.count)
            evict()
        }
    }

    public func clear() {
        lock.withLock {
            try? FileManager.default.removeItem(at: root)
            index = [:]; total = 0
        }
    }

    /// Drops every key of a data version (a new version was published, or the file under it changed).
    public func remove(version: String) {
        lock.withLock {
            load()
            try? FileManager.default.removeItem(at: root.appending(path: version))
            for (k, e) in index! where k.hasPrefix(version + "/") { index![k] = nil; total -= e.size }
        }
    }

    /// Drops every version except `keep`.
    public func remove(versionsExcept keep: Set<String>) {
        let all = lock.withLock { () -> Set<String> in load(); return Set(index!.keys.compactMap { $0.split(separator: "/").first.map(String.init) }) }
        for v in all.subtracting(keep) { remove(version: v) }
    }

    // MARK: private (the lock is held)

    private func file(_ key: String) -> URL { root.appending(path: key + ".t") }

    private func load() {
        guard index == nil else { return }
        var idx: [String: Entry] = [:]
        var sum: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        if let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
            // Oldest first, so that recency from the previous run orders the clock.
            var found: [(String, Int64, Date)] = []
            let prefix = root.standardizedFileURL.path + "/"
            for case let u as URL in en {
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, u.pathExtension == "t" else { continue }
                let p = u.standardizedFileURL.path
                guard p.hasPrefix(prefix) else { continue }
                found.append((String(p.dropFirst(prefix.count).dropLast(2)), Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast))
            }
            for (k, s, d) in found.sorted(by: { $0.2 < $1.2 }) {
                clock += 1
                idx[k] = Entry(size: s, used: clock, written: d)
                sum += s
            }
        }
        index = idx; total = sum
    }

    private func evict() {
        guard total > limit, var idx = index else { return }
        let target = limit - limit / 10  // down to 90% so one write does not evict one file at a time
        for (k, e) in idx.sorted(by: { $0.value.used < $1.value.used }) {
            if total <= target { break }
            try? FileManager.default.removeItem(at: file(k))
            idx[k] = nil; total -= e.size
        }
        index = idx
    }
}
