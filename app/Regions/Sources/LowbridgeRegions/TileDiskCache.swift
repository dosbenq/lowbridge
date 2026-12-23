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
    // NAV-5: pinned keys (saved areas and trips) live in a folder of their own: outside the limit, never evicted, never cleared by
    // `clear()`/`remove(version:)`, and read after the LRU part misses.
    private let pinRoot: URL?
    private var pins: [String: Int64]?
    private var recorded: Set<String>?
    private var held: Set<String> = []

    public init(directory: URL, limitBytes: Int64 = TileDiskCache.defaultLimit, pinnedDirectory: URL? = nil) {
        root = directory
        limit = limitBytes
        pinRoot = pinnedDirectory
    }

    public var limitBytes: Int64 {
        get { lock.withLock { limit } }
        set { lock.withLock { limit = max(0, newValue); load(); evict() } }
    }

    /// Keys that are not evicted, over the limit if need be, until `hold` is called with others: the roads of the trip being driven. They may be downloaded later.
    /// A trip is fetched nearest first, so by age alone the roads needed soonest would go first.
    public func hold(_ keys: Set<String>) { lock.withLock { held = keys; load(); evict() } }

    public var totalBytes: Int64 { lock.withLock { load(); return total } }
    public var count: Int { lock.withLock { load(); return index!.count } }

    /// Whether the key is on the phone (cache or pinned), without reading it.
    public func contains(_ key: String) -> Bool {
        lock.withLock { load(); loadPins(); return index![key] != nil || pins![key] != nil }
    }

    public func get(_ key: String) -> Data? {
        lock.lock()
        load()
        recorded?.insert(key)
        guard var e = index![key] else {
            lock.unlock()
            return getPinned(key)
        }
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

    /// Where the entry is on disk, for readers that open the file themselves (search shards), or nil. Counts as a use. The cache may evict
    /// the file later: a handle opened before that stays valid. A pinned key answers from its pinned file.
    public func url(_ key: String) -> URL? {
        let u = file(key)
        return lock.withLock {
            load(); loadPins()
            let pinned = pins![key] == nil ? nil : pinFile(key)
            guard var e = index![key] else { return pinned }
            guard FileManager.default.fileExists(atPath: u.path) else { index![key] = nil; total -= e.size; return pinned }
            clock += 1; e.used = clock
            if Date().timeIntervalSince(e.written) > 600 {
                e.written = Date()
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: u.path)
            }
            index![key] = e
            return u
        }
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
            recorded?.insert(key)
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

    // MARK: pinned keys (NAV-5)

    public var pinnedBytes: Int64 { lock.withLock { loadPins(); return pins!.values.reduce(0, +) } }
    public var pinnedCount: Int { lock.withLock { loadPins(); return pins!.count } }
    public func isPinned(_ key: String) -> Bool { lock.withLock { loadPins(); return pins![key] != nil } }
    public func pinnedSize(_ key: String) -> Int64? { lock.withLock { loadPins(); return pins![key] } }
    public var pinnedKeys: Set<String> { lock.withLock { loadPins(); return Set(pins!.keys) } }

    /// Starts noting every key read or written (hit or miss). `stopRecording` returns them: how "Save this trip" learns which
    /// cells a route needed without knowing the router's rules.
    public func startRecording() { lock.withLock { recorded = [] } }
    public func stopRecording() -> Set<String> { lock.withLock { let r = recorded ?? []; recorded = nil; return r } }

    /// Pins a key with bytes in hand.
    @discardableResult
    public func pin(_ key: String, _ data: Data) -> Bool {
        guard let url = pinFile(key) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { return false }
        lock.withLock { loadPins(); pins![key] = Int64(data.count) }
        return true
    }

    /// Pins a key that is already in the LRU part (its bytes are copied; the LRU copy stays until evicted). False if it is not there.
    @discardableResult
    public func pinFromCache(_ key: String) -> Bool {
        if isPinned(key) { return true }
        guard lock.withLock({ () -> Bool in load(); return index![key] != nil }), let d = readLRU(key) else { return false }
        return pin(key, d)
    }

    public func unpin(_ keys: some Sequence<String>) {
        lock.withLock {
            loadPins()
            for k in keys {
                if let u = pinFile(k) { try? FileManager.default.removeItem(at: u) }
                pins![k] = nil
            }
        }
    }

    public func unpinAll() {
        lock.withLock { if let r = pinRoot { try? FileManager.default.removeItem(at: r) }; pins = [:] }
    }

    private func readLRU(_ key: String) -> Data? { try? Data(contentsOf: file(key)) }

    /// A pinned key only (not the LRU part).
    public func getPinned(_ key: String) -> Data? {
        guard lock.withLock({ loadPins(); return pins![key] != nil }), let u = pinFile(key) else { return nil }
        return try? Data(contentsOf: u)
    }

    private func pinFile(_ key: String) -> URL? { pinRoot?.appending(path: key + ".t") }

    private func loadPins() {
        guard pins == nil else { return }
        var m: [String: Int64] = [:]
        if let r = pinRoot {
            try? FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
            var rv = URLResourceValues(); rv.isExcludedFromBackup = true
            var rr = r; try? rr.setResourceValues(rv)
            let prefix = r.standardizedFileURL.path + "/"
            if let en = FileManager.default.enumerator(at: r, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) {
                for case let u as URL in en {
                    guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true, u.pathExtension == "t" else { continue }
                    let p = u.standardizedFileURL.path
                    if p.hasPrefix(prefix) { m[String(p.dropFirst(prefix.count).dropLast(2))] = Int64(v.fileSize ?? 0) }
                }
            }
        }
        pins = m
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
            if held.contains(k) { continue }
            try? FileManager.default.removeItem(at: file(k))
            idx[k] = nil; total -= e.size
        }
        index = idx
    }
}
