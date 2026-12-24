// Cell index (cells.json), fetching, xz decoding and a cache of decoded cells (docs/interfaces/graph_cells.md).
import Foundation
#if canImport(Compression)
import Compression
#endif

public struct CellRow {
    public let key: String, level: String, zoom: Int, x: Int, y: Int
    public let nodes: Int, edges: Int, size: Int, rawSize: Int, sha256: String, rawSha256: String
    public let shapeSize: Int?, shapeKey: String?
}

/// `cells.json`: which levels exist and which cells have a file.
public struct CellIndex {
    public let levels: [String: (zoom: Int, maxRoadClass: Int?)]
    public let graph: [String: Any]
    let rows: [String: CellRow]  // "level/x/y"
    public let cellCount: Int

    public init(json: Data) throws {
        guard let o = try JSONSerialization.jsonObject(with: json) as? [String: Any], (o["format_major"] as? NSNumber)?.intValue == Int(CellFile.supportedMajor),
              let lv = o["levels"] as? [String: [String: Any]], let cs = o["cells"] as? [[String: Any]] else { throw CellError.notACell }
        var levels: [String: (Int, Int?)] = [:]
        for (k, v) in lv { levels[k] = ((v["zoom"] as? NSNumber)?.intValue ?? 0, (v["max_road_class"] as? NSNumber)?.intValue) }
        self.levels = levels
        graph = o["graph"] as? [String: Any] ?? [:]
        var rows: [String: CellRow] = [:]
        for c in cs {
            func i(_ k: String) -> Int { (c[k] as? NSNumber)?.intValue ?? 0 }
            func s(_ k: String) -> String { c[k] as? String ?? "" }
            let r = CellRow(key: s("key"), level: s("level"), zoom: i("zoom"), x: i("x"), y: i("y"), nodes: i("nodes"), edges: i("edges"), size: i("size"),
                            rawSize: i("raw"), sha256: s("sha256"), rawSha256: s("raw_sha256"),
                            shapeSize: (c["shape_size"] as? NSNumber)?.intValue, shapeKey: c["shape_size"] == nil ? nil : s("key"))
            rows["\(r.level)/\(r.x)/\(r.y)"] = r
        }
        self.rows = rows; cellCount = rows.count
    }

    public func row(_ level: String, _ x: Int, _ y: Int) -> CellRow? { rows["\(level)/\(x)/\(y)"] }
    public func exists(_ level: String, _ x: Int, _ y: Int) -> Bool { rows["\(level)/\(x)/\(y)"] != nil }
    public var allRows: [CellRow] { Array(rows.values) }
}

/// Where cell files come from: a directory in tests and on the Mac, the app's cached tile reader (same R2 bucket) on the phone.
public protocol CellFetcher {
    /// The stored bytes of the file at `path` (relative, e.g. `local/10/282/404.cell.xz`).
    func fetch(_ path: String) throws -> Data
    /// Called with everything the next round needs before the files are asked for one by one, so a fetcher that goes to the network
    /// can get them at the same time. The default does nothing.
    func prefetch(_ paths: [String], cancel: CancelToken?) throws
}

public extension CellFetcher {
    func prefetch(_ paths: [String], cancel: CancelToken?) throws {}
}

/// Reads cell files from a folder. If `x.cell.xz` is missing, `x.cell` (the same cell, not compressed) is read: test fixtures are stored
/// that way so that they decode on every platform.
public struct FileCellFetcher: CellFetcher {
    public let root: URL
    public init(root: URL) { self.root = root }
    public func fetch(_ path: String) throws -> Data {
        let u = root.appendingPathComponent(path)
        if let d = try? Data(contentsOf: u) { return d }
        if path.hasSuffix(".xz"), let d = try? Data(contentsOf: root.appendingPathComponent(String(path.dropLast(3)))) { return d }
        throw CellError.io("cannot read \(path)")
    }
}

/// `n` results made on up to `width` threads: more would hold that many decoded cells in memory at once.
func parallelMap<T>(_ n: Int, width: Int = 4, _ make: (Int) throws -> T) throws -> [T] {
    var out = [T?](repeating: nil, count: n), next = 0, failed: Error?
    let lock = NSLock()
    withoutActuallyEscaping(make) { make in
        DispatchQueue.concurrentPerform(iterations: min(width, n)) { _ in
            while true {
                let i = lock.withLock { () -> Int in defer { next += 1 }; return failed == nil ? next : n }
                if i >= n { return }
                do {
                    let v = try autoreleasepool(invoking: { try make(i) })
                    lock.withLock { out[i] = v }
                } catch { lock.withLock { failed = failed ?? error } }
            }
        }
    }
    if let e = failed { throw e }
    return out.map { $0! }
}

public final class CellStore {
    public let index: CellIndex
    let fetcher: CellFetcher
    let decode: (Data) throws -> Data
    var cache: [String: CellFile] = [:]
    var order: [String] = []
    /// Cells kept decoded; the oldest go first. Nil: keep all (a Mac run); the app sets a limit.
    public var maxCached: Int?
    /// When set, a decoded cell is written here and memory-mapped: its bytes are then file pages the system can drop and read again, not
    /// memory counted against the app. A phone wants this; the folder's files are removed as soon as they are mapped.
    public var scratchDirectory: URL?
    // Counters for the gate and for timing: compressed bytes fetched (each file once while it stays cached), decoded bytes, and time spent.
    public private(set) var fetchedBytes = 0, fetchedFiles = 0, decodedBytes = 0
    public private(set) var fetchSeconds = 0.0, decodeSeconds = 0.0

    public init(fetcher: CellFetcher, decode: @escaping (Data) throws -> Data = CellStore.defaultDecode) throws {
        self.fetcher = fetcher; self.decode = decode
        index = try CellIndex(json: try fetcher.fetch("cells.json"))
    }

    public convenience init(root: URL) throws { try self.init(fetcher: FileCellFetcher(root: root)) }

    public func resetCounters() { fetchedBytes = 0; fetchedFiles = 0; decodedBytes = 0; fetchSeconds = 0; decodeSeconds = 0 }
    public func clearCache() { cache = [:]; order = [] }
    public var loadedCells: Int { cache.count }

    /// Tells the fetcher which of these cells are about to be read and are not decoded yet (one network round, not one per cell).
    public func prefetch(_ cells: [(level: String, tile: CellTile)], cancel: CancelToken? = nil) throws {
        let paths = cells.compactMap { c -> String? in
            guard let row = index.row(c.level, c.tile.x, c.tile.y), cache[row.key] == nil else { return nil }
            return row.key + ".cell.xz"
        }
        guard !paths.isEmpty else { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer { fetchSeconds += Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9 }
        try fetcher.prefetch(paths, cancel: cancel)
    }

    /// The cells of `want` that exist, in that order. What is not decoded yet is fetched in one round and decoded on a few threads at once.
    /// `announced`: the caller has called the fetcher's `prefetch` for them already.
    public func cells(_ want: [(level: String, tile: CellTile)], cancel: CancelToken? = nil, announced: Bool = false) throws -> [CellFile] {
        if !announced { try prefetch(want, cancel: cancel) }
        let new = want.compactMap { index.row($0.level, $0.tile.x, $0.tile.y) }.filter { cache[$0.key] == nil }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let stored = try new.map { try fetcher.fetch($0.key + ".cell.xz") }
        let t1 = DispatchTime.now().uptimeNanoseconds
        let made = try parallelMap(new.count) { i -> (CellFile, Int) in
            let raw = try decode(stored[i])
            return (try CellFile(scratchDirectory.map { try Self.mapped(raw, in: $0) } ?? raw), raw.count)
        }
        let t2 = DispatchTime.now().uptimeNanoseconds
        fetchSeconds += Double(t1 - t0) / 1e9; decodeSeconds += Double(t2 - t1) / 1e9
        var out: [String: CellFile] = [:]
        for (i, r) in new.enumerated() {
            fetchedBytes += stored[i].count; fetchedFiles += 1; decodedBytes += made[i].1
            cache[r.key] = made[i].0; order.append(r.key); out[r.key] = made[i].0
        }
        let files = want.compactMap { w in index.row(w.level, w.tile.x, w.tile.y).flatMap { out[$0.key] ?? cache[$0.key] } }
        if !holding { trim() }
        return files
    }

    /// The same, a few cells at a time: the next few are on their way while these are decoded, and no more than that is held compressed.
    /// `progress` gets the stored bytes read so far and wanted in all, of the cells that were not decoded yet.
    func cells(_ want: [(level: String, tile: CellTile)], batch: Int, cancel: CancelToken?, progress: ((Int, Int) -> Void)?) throws -> [CellFile] {
        let batches = stride(from: 0, to: want.count, by: batch).map { Array(want[$0..<min($0 + batch, want.count)]) }
        let missing = batches.map { $0.compactMap { index.row($0.level, $0.tile.x, $0.tile.y) }.filter { cache[$0.key] == nil } }
        let total = missing.reduce(0) { $0 + $1.reduce(0) { $0 + $1.size } }
        let fetcher = fetcher, lock = NSLock(), ready = DispatchSemaphore(value: 0), room = DispatchSemaphore(value: 0)
        // Two batches ahead. Signalled here, not `value: 2`: libdispatch traps when a semaphore is freed below the value it was made with,
        // which happened when a cancelled or failed read left the prefetch thread waiting.
        room.signal(); room.signal()
        var failed: [Error?] = missing.map { _ in nil }, stop = false, waited = 0.0, read = 0, out: [CellFile] = []
        DispatchQueue.global(qos: .userInitiated).async {
            for (i, rows) in missing.enumerated() {
                room.wait()
                if lock.withLock({ stop }) { ready.signal(); return }
                do { if !rows.isEmpty { try fetcher.prefetch(rows.map { $0.key + ".cell.xz" }, cancel: cancel) } } catch { lock.withLock { failed[i] = error; stop = true } }
                ready.signal()
                if lock.withLock({ stop }) { return }
            }
        }
        defer { lock.withLock { stop = true }; room.signal(); room.signal() }
        if total > 0 { progress?(0, total) }
        for (i, b) in batches.enumerated() {
            let t0 = DispatchTime.now().uptimeNanoseconds
            ready.wait()
            waited += Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
            if let e = lock.withLock({ failed[i] }) { throw e }
            if cancel?.isCancelled == true { throw RouteError(code: "cancelled", message: "the request was cancelled") }
            out += try cells(b, cancel: cancel, announced: true)
            read += missing[i].reduce(0) { $0 + $1.size }
            if !missing[i].isEmpty { progress?(read, total) }
            room.signal()
        }
        fetchSeconds += waited
        return out
    }

    /// The cell of `level` at tile x/y, fetched and decoded on first use; nil when no file exists for it.
    public func cell(_ level: String, _ x: Int, _ y: Int) throws -> CellFile? {
        guard let row = index.row(level, x, y) else { return nil }
        if let c = cache[row.key] { return c }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let stored = try fetcher.fetch(row.key + ".cell.xz")
        let t1 = DispatchTime.now().uptimeNanoseconds
        let raw = try decode(stored)
        let c = try CellFile(scratchDirectory.map { try Self.mapped(raw, in: $0) } ?? raw)
        let t2 = DispatchTime.now().uptimeNanoseconds
        fetchedBytes += stored.count; fetchedFiles += 1; decodedBytes += raw.count
        fetchSeconds += Double(t1 - t0) / 1e9; decodeSeconds += Double(t2 - t1) / 1e9
        cache[row.key] = c; order.append(row.key)
        if !holding { trim() }
        return c
    }

    /// While true, `maxCached` waits: the rounds of one long trip read the same cells again and again.
    var holding = false { didSet { if !holding { trim() } } }
    private func trim() {
        guard let m = maxCached, order.count > m else { return }
        for k in order.prefix(order.count - m) { cache[k] = nil }
        order.removeFirst(order.count - m)
    }

    /// `bytes` as a memory-mapped file that has no name any more: the mapping keeps it alive, and nothing is left behind after a crash.
    static func mapped(_ bytes: Data, in dir: URL) throws -> Data {
        let u = dir.appendingPathComponent("cell-\(UUID().uuidString)")
        try bytes.write(to: u)
        defer { try? FileManager.default.removeItem(at: u) }
        return try Data(contentsOf: u, options: .alwaysMapped)
    }

    /// Streams `data` through the system xz decoder when it is an xz file; anything else is returned as it is (an uncompressed cell).
    public static func defaultDecode(_ data: Data) throws -> Data {
        guard data.count >= 6, data.prefix(6) == Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) else { return data }
        #if canImport(Compression)
        return try xzDecode(data)
        #else
        throw CellError.unsupportedCompression
        #endif
    }
}

#if canImport(Compression)
/// Decodes one xz file (LZMA2) in memory with the system Compression framework: the same codec as the region downloads' StreamDecoder.
public func xzDecode(_ input: Data) throws -> Data {
    let chunk = 1 << 20
    let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
    let out = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
    defer { stream.deallocate(); out.deallocate() }
    guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZMA) == COMPRESSION_STATUS_OK else { throw CellError.corrupt("xz init") }
    defer { compression_stream_destroy(stream) }
    var result = Data()
    result.reserveCapacity(input.count * 4)
    return try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Data in
        stream.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress!
        stream.pointee.src_size = raw.count
        stream.pointee.dst_ptr = out; stream.pointee.dst_size = chunk
        while true {
            let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            let produced = chunk - stream.pointee.dst_size
            if produced > 0 { result.append(out, count: produced) }
            stream.pointee.dst_ptr = out; stream.pointee.dst_size = chunk
            switch status {
            case COMPRESSION_STATUS_END: return result
            case COMPRESSION_STATUS_ERROR: throw CellError.corrupt("xz stream")
            default: if stream.pointee.src_size == 0 && produced < chunk { throw CellError.corrupt("xz stream ends early") }
            }
        }
    }
}
#endif
