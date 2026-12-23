import Foundation

/// NAV-5 / WW-9: the rules of a background download and the loop that follows them. The loop knows nothing about tiles or cells: it is
/// given jobs with a size and a distance along the route, and closures that fetch and keep them.

public struct DownloadPolicy: Sendable, Equatable {
    /// "Download on Wi-Fi only" for the far part of a route (the setting).
    public var wifiOnlyFar = false
    /// Jobs nearer than this along the route always download, whatever the connection.
    public var alwaysKm = 20.0
    public var maxParallel = 4
    /// Bytes started per rolling minute; 0 means no limit.
    public var maxBytesPerMinute = 40 << 20
    public init(wifiOnlyFar: Bool = false, alwaysKm: Double = 20, maxParallel: Int = 4, maxBytesPerMinute: Int = 40 << 20) {
        self.wifiOnlyFar = wifiOnlyFar; self.alwaysKm = alwaysKm; self.maxParallel = max(1, maxParallel); self.maxBytesPerMinute = maxBytesPerMinute
    }

    /// Whether a job `km` along the route may start on this connection.
    public func allows(km: Double, onExpensive: Bool) -> Bool { !(wifiOnlyFar && onExpensive) || km <= alwaysKm }
}

/// Rolling-minute budget. `reserve(n)` returns when `n` more bytes may start (a job larger than the whole budget goes alone).
public actor ByteBudget {
    private var limit: Int
    private var starts: [(t: Double, n: Int)] = []
    private let now: @Sendable () -> Double
    private let sleep: @Sendable (Double) async -> Void

    public init(bytesPerMinute: Int, now: @escaping @Sendable () -> Double = { Date().timeIntervalSinceReferenceDate },
                sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        limit = bytesPerMinute; self.now = now; self.sleep = sleep
    }

    public func reserve(_ n: Int) async {
        guard limit > 0 else { return }
        while !Task.isCancelled {
            let t = now()
            starts.removeAll { t - $0.t >= 60 }
            let used = starts.reduce(0) { $0 + $1.n }
            if used == 0 || used + n <= limit { starts.append((t, n)); return }
            // wait until enough of the oldest starts have left the window
            var need = used + n - limit, wake = 60.0
            for s in starts { need -= s.n; if need <= 0 { wake = s.t + 60 - t; break } }
            await sleep(max(0.05, wake))
        }
    }
}

public struct DownloadJob: Sendable {
    public var id: String
    public var bytes: Int
    public var km: Double
    /// Already on the phone: skipped (this is how a download resumes).
    public var have: @Sendable () -> Bool
    /// Fetches it and keeps it (or throws). Returns the bytes kept.
    public var run: @Sendable () async throws -> Int
    public init(id: String, bytes: Int, km: Double, have: @escaping @Sendable () -> Bool, run: @escaping @Sendable () async throws -> Int) {
        self.id = id; self.bytes = bytes; self.km = km; self.have = have; self.run = run
    }
}

public struct DownloadReport: Sendable, Equatable {
    public var done = 0, skipped = 0, deferred = 0, failed = 0
    public var bytes = 0
    public var deferredBytes = 0
    public var cancelled = false
    public var firstError: String?
    /// Nothing is missing: every job is on the phone.
    public var complete: Bool { deferred == 0 && failed == 0 && !cancelled }
}

public enum OfflineDownloader {
    /// Runs the jobs in the order given (driving order for a route), `policy.maxParallel` at a time, within the byte budget. A job the
    /// policy does not allow on an expensive connection is deferred, not failed. After the first failure of a kind that means "no
    /// connection" (`stopOnFailure`) the rest are not tried: they would each wait out a timeout.
    public static func run(_ jobs: [DownloadJob], policy: DownloadPolicy, onExpensive: @escaping @Sendable () -> Bool, budget: ByteBudget? = nil,
                           stopOnFailure: Bool = true, progress: (@Sendable (DownloadReport) -> Void)? = nil) async -> DownloadReport {
        let budget = budget ?? ByteBudget(bytesPerMinute: policy.maxBytesPerMinute)
        let state = Box()
        var report = DownloadReport()
        var next = jobs.makeIterator()
        await withTaskGroup(of: (DownloadJob, Result<Int, Error>?).self) { group in
            func pick() -> DownloadJob? {
                while let j = next.next() {
                    if j.have() { report.skipped += 1; continue }
                    if !policy.allows(km: j.km, onExpensive: onExpensive()) { report.deferred += 1; report.deferredBytes += j.bytes; continue }
                    return j
                }
                return nil
            }
            // Keep this out of `group.addTask { }`: with the do-catch written there, a release build (Swift 6.4.4) returned from here while jobs
            // were still running, which lost them from the report or crashed. `testRunWaitsForEveryJob` in a release build shows it.
            let work: @Sendable (DownloadJob) async -> (DownloadJob, Result<Int, Error>?) = { j in
                if Task.isCancelled || state.stopped { return (j, nil) }
                await budget.reserve(j.bytes)
                if Task.isCancelled || state.stopped { return (j, nil) }
                do { return (j, .success(try await j.run())) } catch { return (j, .failure(error)) }
            }
            for _ in 0..<policy.maxParallel { guard let j = pick() else { break }; group.addTask { await work(j) } }
            while let (j, r) = await group.next() {
                switch r {
                case .success(let n)?: report.done += 1; report.bytes += n
                case .failure(let e)?:
                    report.failed += 1; if report.firstError == nil { report.firstError = "\(e)" }
                    if stopOnFailure { state.stop() }
                case nil: if Task.isCancelled { report.cancelled = true } else { report.failed += 1 }; _ = j
                }
                progress?(report)
                if !state.stopped, !Task.isCancelled, let j = pick() { group.addTask { await work(j) } }
            }
        }
        if Task.isCancelled { report.cancelled = true }
        // jobs never started after a stop count as failed (not on the phone, not deferred by policy)
        if state.stopped { while let j = next.next() { if !j.have() { report.failed += 1 } } }
        return report
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var s = false
        var stopped: Bool { lock.withLock { s } }
        func stop() { lock.withLock { s = true } }
    }
}

/// A saved area or trip, as listed on the Offline maps screen.
public struct SavedArea: Codable, Identifiable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case area, trip }
    public enum State: String, Codable, Sendable { case downloading, complete, waitingForWiFi, failed, paused }
    public var id: String
    public var name: String
    public var kind: Kind
    public var bbox: [Double]
    public var createdAt: Date
    public var state: State
    public var plannedBytes: Int
    public var savedBytes: Int
    /// Pin keys of the tile cache and of the cell cache this area holds.
    public var tileKeys: [String]
    public var cellKeys: [String]
    /// sha256 of each cell when it was saved: an update fetches only the cells whose hash changed.
    public var cellSha: [String: String]
    public var cellVersion: String?
    public init(id: String = UUID().uuidString, name: String, kind: Kind, bbox: [Double], createdAt: Date = Date(), state: State = .downloading,
                plannedBytes: Int = 0, savedBytes: Int = 0, tileKeys: [String] = [], cellKeys: [String] = [], cellSha: [String: String] = [:], cellVersion: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.bbox = bbox; self.createdAt = createdAt; self.state = state
        self.plannedBytes = plannedBytes; self.savedBytes = savedBytes; self.tileKeys = tileKeys; self.cellKeys = cellKeys; self.cellSha = cellSha; self.cellVersion = cellVersion
    }
}

extension SavedArea {
    /// What this area should have on the phone and does not, by the pinned files themselves and not by `state`: a build of 2026-12 could
    /// call a save complete with next to nothing downloaded. A cell whose size is not the planned one counts as missing (its bytes were
    /// checked against its sha256 before it was kept). `plan` gives the sizes; without it only presence is checked.
    public func missing(tiles: TileDiskCache, cells: TileDiskCache, plan: [SaveItem] = []) -> [SaveItem] {
        var known: [String: SaveItem] = [:]
        for i in plan { known[i.key] = i }
        var out: [SaveItem] = []
        for k in tileKeys where !tiles.isPinned(k) {
            let p = k.split(separator: "/").compactMap { Int($0) }  // t/z/x/y
            guard p.count == 3 else { continue }
            out.append(known[k] ?? SaveItem(kind: .tile, key: k, tile: TileID(z: p[0], x: p[1], y: p[2]), path: nil, bytes: 0, km: 0, sha256: nil))
        }
        for full in cellKeys {
            guard let slash = full.firstIndex(of: "/") else { continue }
            let k = String(full[full.index(after: slash)...]), sha = cellSha[k]
            let planned = known[k].flatMap { $0.sha256 == sha ? $0 : nil }  // an updated area's plan file is the old version's
            if let size = cells.pinnedSize(full), planned == nil || size == Int64(planned!.bytes) { continue }
            out.append(planned ?? SaveItem(kind: .cell, key: k, tile: nil, path: nil, bytes: 0, km: 0, sha256: sha))
        }
        return out
    }
}

/// The list of saved areas on disk (`areas.json`), and the rule for deleting one: a pinned key goes only when no other area holds it.
public final class SavedAreaStore: @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()
    private var areas: [SavedArea]

    public init(file: URL) {
        self.file = file
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let d = (try? Data(contentsOf: file)).flatMap { try? dec.decode([SavedArea].self, from: $0) }
        areas = d ?? []
    }

    public var all: [SavedArea] { lock.withLock { areas } }
    public func area(_ id: String) -> SavedArea? { lock.withLock { areas.first { $0.id == id } } }

    public func upsert(_ a: SavedArea) {
        lock.withLock {
            if let i = areas.firstIndex(where: { $0.id == a.id }) { areas[i] = a } else { areas.append(a) }
            save()
        }
    }

    /// Removes the area. Returns the keys no remaining area holds (tile keys, cell keys), for the caller to unpin.
    public func remove(_ id: String) -> (tiles: Set<String>, cells: Set<String>) {
        lock.withLock {
            guard let i = areas.firstIndex(where: { $0.id == id }) else { return ([], []) }
            let gone = areas.remove(at: i)
            let tiles = Set(areas.flatMap(\.tileKeys)), cells = Set(areas.flatMap(\.cellKeys))
            save()
            return (Set(gone.tileKeys).subtracting(tiles), Set(gone.cellKeys).subtracting(cells))
        }
    }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? enc.encode(areas) { try? d.write(to: file, options: .atomic) }
    }
}
