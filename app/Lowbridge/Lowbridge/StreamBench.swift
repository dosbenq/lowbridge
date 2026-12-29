import MapLibre
import Network
import os
import UIKit

/// WW-0 debug setting "Stream map tiles from URL" (off by default). When on, the basemap reads the same NC
/// PMTiles file over HTTPS range requests instead of from Documents. `-streamtiles YES` at launch, or the switch in
/// Settings › Advanced › Debug (applies on the next launch); `-streamurl <url>` points it at another copy.
enum TileStream {
    static let defaultURL = "https://github.com/dosbenq/lowbridge/releases/download/test-tiles-nc/nc-z14.pmtiles"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "streamtiles") }
    static var url: String { UserDefaults.standard.string(forKey: "streamurl") ?? defaultURL }
    /// The `pmtiles://` source URL when streaming, else nil.
    static var source: String? { enabled ? "pmtiles://" + url : nil }
}

/// Counts what MapLibre fetches over the network: one URLSession (task delegate only, so MapLibre's completion
/// handlers still run) handed to MapLibre before any map exists. No HTTP cache, so every range read is a real fetch.
/// Installed only when streaming or benchmarking.
final class NetMeter: NSObject, MLNNetworkConfigurationDelegate, URLSessionTaskDelegate {
    static let shared = NetMeter()
    struct Request { var end: Double, ms: Double, status: Int, bytes: Int64, hops: Int, ranged: Bool, failed: Bool, cancelled: Bool }
    private let log = OSAllocatedUnfairLock(initialState: [Request]())
    private let path = OSAllocatedUnfairLock(initialState: "unknown")
    private let monitor = NWPathMonitor()
    private(set) var hosts = OSAllocatedUnfairLock(initialState: Set<String>())
    /// Requests are logged (for the benches) only when something is measuring; the log would otherwise grow all session.
    private let recording = StreamBench.enabled || TileStream.enabled
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.protocolClasses = [TileURLProtocol.self] + (TileCache.enabled ? [TileCacheProtocol.self] : []) + (c.protocolClasses ?? [])  // WW-2, WW-18
        c.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()
    /// WW-18: the same session without the cache protocol; the cache fetches its misses and validation through it, so
    /// those requests are metered like any other and a cache hit is not metered as a request.
    lazy var rawSession: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    static func install() {
        MLNNetworkConfiguration.sharedManager.delegate = shared
        shared.monitor.pathUpdateHandler = { p in
            shared.path.withLock { $0 = p.usesInterfaceType(.wifi) ? "wifi" : p.usesInterfaceType(.cellular) ? "cellular"
                : p.status == .satisfied ? "other" : "none" }
        }
        shared.monitor.start(queue: .global(qos: .utility))
    }

    var network: String { path.withLock { $0 } }
    var requests: [Request] { log.withLock { $0 } }

    func session(for configuration: MLNNetworkConfiguration) -> URLSession { session }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard recording else { return }
        if session !== rawSession, TileCache.handles(task.originalRequest) { return }  // WW-18: counted on rawSession (a hit costs no request)
        let t = metrics.transactionMetrics
        let bytes = t.reduce(Int64(0)) { $0 + $1.countOfResponseBodyBytesReceived + $1.countOfResponseHeaderBytesReceived }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let r = Request(end: CACurrentMediaTime(), ms: metrics.taskInterval.duration * 1000, status: status, bytes: bytes,
                        hops: t.count, ranged: task.originalRequest?.value(forHTTPHeaderField: "Range") != nil,
                        failed: task.error != nil && (task.error as? URLError)?.code != .cancelled,
                        cancelled: (task.error as? URLError)?.code == .cancelled)
        log.withLock { $0.append(r) }
        hosts.withLock { h in for x in t { if let host = x.request.url?.host() { h.insert(host) } } }
    }
}

/// `-streambench 1` (WW-0): one run of the streaming gate on the current source (local file, or `-streamtiles YES`).
/// 1. Cold start: process start to the first fully drawn frame at `-camera` (the script passes Durham z14).
/// 2. Fast pan Raleigh to Durham at z13 in 2 s (camera set once a frame), then hold until every tile is drawn.
/// 3. Pinch zoom-out z16 to z8 over Durham through MapLibre's own pinch handler (LB-078's FakePinch: four strokes
///    with flings), then hold until every tile is drawn.
/// Per gesture: render-frame gaps while moving, main-thread gaps through the hold, the longest stretch where a probe
/// point had no real tile (`no_detail`, LB-078's underlay may still show), time until fully drawn after the gesture
/// (-1: not within 15 s), and the requests, redirects and bytes fetched. Writes Documents/bench/ww0-<label>.json.
final class StreamBench {
    static let enabled = UserDefaults.standard.integer(forKey: "streambench") > 0
    static let shared = StreamBench()
    private static let durham = CLLocationCoordinate2D(latitude: 35.9940, longitude: -78.8986)
    private static let raleigh = CLLocationCoordinate2D(latitude: 35.7796, longitude: -78.6382)

    private weak var map: MLNMapView?
    private var link: CADisplayLink?
    private var mapCreated = 0.0, coldDone = false
    private var results: [String: Any] = [:]
    private var steps: [Step] = []
    private var step: Step?
    private enum Kind { case pan, pinch }
    private struct Step { let name: String, kind: Kind }
    private enum Phase { case idle, settle, move, hold }
    private var phase = Phase.idle
    private var phaseStart = 0.0, moveEnd = 0.0, lastProbe = 0.0, idleAt: Double?, netMark = 0
    private var frames: [Double] = [], ticks: [Double] = [], probes: [Probe.Sample] = []
    private let fake = FakePinch()
    private var stroke = -1

    /// Called from AppDelegate before any map view exists.
    static func setUp() {
        NetMeter.install()  // WW-2: MapLibre's tile requests always go through the tile URLProtocol
        TileSource.shared.start()
        guard TileStream.enabled || enabled else { return }
        TileCache.shared.validate()
        guard enabled else { return }
        UIApplication.shared.isIdleTimerDisabled = true
        // Every run starts cold: MapLibre keeps fetched tile ranges in its ambient cache and on the next launch
        // only revalidates them (304). Delete that database before MapLibre opens it (the app has no offline packs).
        let db = URL.applicationSupportDirectory.appending(path: (Bundle.main.bundleIdentifier ?? "") + "/.mapbox")
        for f in ["cache.db", "cache.db-wal", "cache.db-shm", "cache.db-journal"] { try? FileManager.default.removeItem(at: db.appending(path: f)) }
    }

    func attach(_ map: MLNMapView) {
        self.map = map
        mapCreated = CACurrentMediaTime()
        // Fall back if the first full render never comes (e.g. the URL is unreachable).
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.coldStart(drawn: false) }
    }

    // MARK: events from the map view

    func frame(_ now: Double) { if phase == .move { frames.append(now) } }
    func idle() { idleAt = CACurrentMediaTime() }
    func rendered(fully: Bool) { if fully { coldStart(drawn: true) } }

    private func coldStart(drawn: Bool) {
        guard !coldDone else { return }
        coldDone = true
        let now = CACurrentMediaTime(), n = NetMeter.shared.requests
        results["cold_start"] = [
            "drawn": drawn,
            "launch_to_drawn_s": drawn ? Date().timeIntervalSince(Self.processStart()) : -1,
            "tile_cache": TileCache.shared.stats, "tile_source": TileSource.shared.counts,
            "map_to_drawn_s": drawn ? now - mapCreated : -1,
        ].merging(Self.net(n[...]), uniquingKeysWith: { a, _ in a })
        netMark = n.count
        print("WW0 cold start \(drawn ? String(format: "%.2f s", now - mapCreated) : "not drawn") requests \(n.count)")
        DispatchQueue.main.asyncAfter(deadline: .now() + PinchBench.delay) { self.start() }
    }

    private func start() {
        steps = [Step(name: "pan_raleigh_durham_z13", kind: .pan), Step(name: "pinch_durham_z16_z8", kind: .pinch)]
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
        next()
    }

    private func next() {
        guard let map, !steps.isEmpty else { return finish() }
        let s = steps.removeFirst()
        step = s
        switch s.kind {
        case .pan: map.setCenter(Self.raleigh, zoomLevel: 13, animated: false)
        case .pinch: map.setCenter(Self.durham, zoomLevel: 16, animated: false)
        }
        phase = .settle; phaseStart = CACurrentMediaTime(); idleAt = nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let map, let step else { return }
        let now = CACurrentMediaTime()
        switch phase {
        case .idle: return
        case .settle:  // the start view fully drawn and quiet for 0.5 s (or 20 s), so the gesture starts clean
            if let i = idleAt, i > phaseStart + 0.1, now - i > 0.5 { begin(now) } else if now - phaseStart > 20 { begin(now) }
        case .move:
            ticks.append(now)
            probe(now)
            if step.kind == .pan {
                let f = min(1, (now - phaseStart) / 2)
                let c = CLLocationCoordinate2D(latitude: Self.raleigh.latitude + (Self.durham.latitude - Self.raleigh.latitude) * f,
                                               longitude: Self.raleigh.longitude + (Self.durham.longitude - Self.raleigh.longitude) * f)
                map.setCenter(c, zoomLevel: 13, animated: false)
                if f >= 1 { toHold(now) }
            } else {
                pinch(map, now - phaseStart, now)
            }
        case .hold:  // until every tile is drawn and the map goes idle (or 15 s)
            ticks.append(now)
            probe(now)
            if let i = idleAt, i > moveEnd { end(now, idle: i) } else if now - moveEnd > 15 { end(now, idle: nil) }
        }
    }

    private func begin(_ now: Double) {
        frames = []; ticks = []; probes = []; stroke = -1; fake.state = .possible
        netMark = NetMeter.shared.requests.count
        phase = .move; phaseStart = now; lastProbe = 0
    }

    private func toHold(_ now: Double) { phase = .hold; moveEnd = now; idleAt = nil }

    /// LB-078's pinch: four strokes in 2 s, each 0.35 s pinching out 1.6 zoom levels then an outward fling.
    private func pinch(_ map: MLNMapView, _ t: Double, _ now: Double) {
        let period = 0.5, length = 0.35, strokes = 4
        let sel = NSSelectorFromString("handlePinchGesture:")
        guard map.responds(to: sel) else { return toHold(now) }
        let k = Int(t / period), u = t - Double(k) * period
        fake.host = map
        fake.point = CGPoint(x: map.bounds.midX + 20, y: map.bounds.midY - 40)
        if k < strokes && k != stroke && u < length {
            stroke = k
            fake.state = .began; fake.scale = 1; fake.speed = 0
            map.perform(sel, with: fake)
        }
        if k == stroke && fake.state != .ended {
            if u < length {
                fake.state = .changed; fake.scale = pow(2, -1.6 * u / length)
            } else {
                fake.state = .ended; fake.scale = pow(2, -1.6); fake.speed = -2
            }
            map.perform(sel, with: fake)
        }
        if k >= strokes && u > 0.3 { toHold(now) }
    }

    private func probe(_ now: Double) {
        guard let map, now - lastProbe >= 0.05 else { return }
        lastProbe = now
        probes.append(Probe.sample(map, now))
    }

    private func end(_ now: Double, idle: Double?) {
        guard let step else { return }
        let gaps = zip(frames.dropFirst(), frames).map { ($0 - $1) * 1000 }
        let tickGaps = zip(ticks.dropFirst(), ticks).map { ($0 - $1) * 1000 }
        let all = NetMeter.shared.requests
        let worst: Double = max(gaps.max() ?? 0, tickGaps.max() ?? 0)
        let drawn: Double = idle.map { $0 - moveEnd } ?? -1
        let r: [String: Any] = [
            "end_zoom": map?.zoomLevel ?? 0,
            "move_s": moveEnd - phaseStart,
            "frames": frames.count,
            "frame_ms_median": Self.pct(gaps, 0.5), "frame_ms_p95": Self.pct(gaps, 0.95), "frame_ms_max": gaps.max() ?? 0,
            "main_thread_gap_ms_max": tickGaps.max() ?? 0,
            "worst_stall_ms": worst,
            "stalls_over_250ms": (gaps + tickGaps).filter { $0 > 250 }.count,
            "no_detail_any_ms_longest": Probe.longest(probes, \.noDetail, 1, now),
            "no_detail_all_ms_longest": Probe.longest(probes, \.noDetail, 9, now),
            "blank_any_ms_longest": Probe.longest(probes, \.blank, 1, now),
            "drawn_after_gesture_s": drawn,
        ].merging(Self.net(all[min(netMark, all.count)...]), uniquingKeysWith: { a, _ in a })
        results[step.name] = r
        print("WW0 \(step.name): worst \(Int(worst)) ms, drawn +\(String(format: "%.2f", drawn)) s, "
              + "requests \(r["requests"]!), bytes \(r["bytes"]!)")
        phase = .idle
        self.step = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.next() }
    }

    private func finish() {
        link?.invalidate(); link = nil
        var u = utsname(); uname(&u)
        let model = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let d = UserDefaults.standard, all = NetMeter.shared.requests
        var out: [String: Any] = [
            "label": d.string(forKey: "ww0label") ?? "", "sha": d.string(forKey: "ww0sha") ?? "",
            "stream": TileStream.enabled, "tile_cache": TileCache.shared.stats, "tile_source": TileSource.shared.counts, "network": NetMeter.shared.network,
            "hosts": NetMeter.shared.hosts.withLock { Array($0).sorted() },
            "device": model, "ios": UIDevice.current.systemVersion, "fix": MapPerf.enabled,
            "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled, "thermal_state": ProcessInfo.processInfo.thermalState.rawValue,
            "total": Self.net(all[...]),
        ]
        out.merge(results) { a, _ in a }
        let dir = URL.documentsDirectory.appending(path: "bench")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let label = (out["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "run"
        let file = dir.appending(path: "ww0-\(label).json")
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) { try? data.write(to: file) }
        UIApplication.shared.isIdleTimerDisabled = false
        print("WW0 done \(file.lastPathComponent)")
    }

    // MARK: helpers

    private static func net(_ r: ArraySlice<NetMeter.Request>) -> [String: Any] {
        let ms = r.map(\.ms)
        return [
            "requests": r.count, "bytes": r.reduce(Int64(0)) { $0 + $1.bytes },
            "redirected": r.filter { $0.hops > 1 }.count, "status_206": r.filter { $0.status == 206 }.count,
            "status_200": r.filter { $0.status == 200 }.count, "failed": r.filter(\.failed).count,
            "cancelled": r.filter(\.cancelled).count,
            "status": Dictionary(grouping: r, by: { String($0.status) }).mapValues(\.count),
            "request_ms_median": pct(ms, 0.5), "request_ms_p95": pct(ms, 0.95), "request_ms_max": ms.max() ?? 0,
            "slowest_ms": Array(ms.sorted(by: >).prefix(5)).map { ($0 * 10).rounded() / 10 },
        ]
    }

    private static func pct(_ v: [Double], _ q: Double) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[min(s.count - 1, Int(Double(s.count - 1) * q + 0.5))]
    }

    private static func processStart() -> Date {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let tv = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }
}

// MARK: WW-18 cold-start cache for streamed tiles

/// Streaming only (`TileStream.enabled`; `-streamcache NO` turns it off for before/after runs). Keeps the byte ranges
/// MapLibre reads from the remote PMTiles file (the header and root directory in the first 16 KiB, then the leaf
/// directories and tiles of what was viewed last) in Caches, so a cold start can draw from disk before the network
/// answers. A range is served only while the remote file is the one it came from: the identity (ETag and total size) is
/// stored with the ranges, re-read from the server on every launch (one 1-byte range request, in the background) and
/// compared with every later response; a different ETag or size drops every cached range and MapLibre reloads the style.
/// The cap is 64 MiB; the least recently used ranges go first. The ranges are our own OSM-derived tiles, which the
/// ODbL allows us to keep; nothing is cached for any other URL.
final class TileCache {
    static let shared = TileCache()
    static var enabled: Bool {
        guard TileStream.enabled else { return false }
        return UserDefaults.standard.object(forKey: "streamcache") == nil || UserDefaults.standard.bool(forKey: "streamcache")
    }
    /// Posted (main queue) after the remote file changed and the cache was dropped.
    static let invalidated = Notification.Name("TileCacheInvalidated")
    private static let capBytes = 64 << 20, maxEntry = 4 << 20

    static func handles(_ r: URLRequest?) -> Bool {
        guard enabled, let r, r.httpMethod == nil || r.httpMethod == "GET", r.url?.absoluteString == TileStream.url else { return false }
        return range(r) != nil
    }
    /// `bytes=a-b` -> (a, b)
    static func range(_ r: URLRequest) -> (Int, Int)? {
        guard let h = r.value(forHTTPHeaderField: "Range"), h.hasPrefix("bytes=") else { return nil }
        let p = h.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 2, let a = Int(p[0]), let b = Int(p[1]), b >= a else { return nil }
        return (a, b)
    }

    struct Identity: Codable, Equatable { var etag: String, size: Int }
    private let dir = URL.cachesDirectory.appending(path: "tilecache", directoryHint: .isDirectory)
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private struct State { var id: Identity?, hits = 0, misses = 0, hitBytes = 0, writes = 0, dropped = 0, validated = "pending" }

    private init() {
        guard Self.enabled else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // the cache is for one URL: another URL starts empty
        let url = dir.appending(path: "url.txt")
        if (try? String(contentsOf: url, encoding: .utf8)) != TileStream.url {
            drop()
            try? TileStream.url.write(to: url, atomically: true, encoding: .utf8)
        }
        let id = (try? Data(contentsOf: dir.appending(path: "id.json"))).flatMap { try? JSONDecoder().decode(Identity.self, from: $0) }
        lock.withLock { $0.id = id }
        if id == nil { dropRanges() }  // ranges without an identity cannot be checked
    }

    var stats: [String: Any] {
        lock.withLock { ["enabled": Self.enabled, "hits": $0.hits, "misses": $0.misses, "hit_bytes": $0.hitBytes,
                         "writes": $0.writes, "dropped_for_change": $0.dropped, "validated": $0.validated,
                         "identity": $0.id != nil] }
    }

    /// Background check against the server: one 1-byte range request.
    func validate() {
        guard Self.enabled, let url = URL(string: TileStream.url) else { return }
        var r = URLRequest(url: url)
        r.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        NetMeter.shared.rawSession.dataTask(with: r) { [self] _, resp, _ in
            guard let h = resp as? HTTPURLResponse, h.statusCode == 206, let id = Self.identity(h) else {
                lock.withLock { $0.validated = "unreachable" }  // offline: keep serving what we have
                return
            }
            let old = lock.withLock { $0.id }
            adopt(id)
            lock.withLock { $0.validated = old == nil ? "new" : old == id ? "same" : "changed" }
        }.resume()
    }

    static func identity(_ h: HTTPURLResponse) -> Identity? {
        guard let cr = h.value(forHTTPHeaderField: "Content-Range"), let total = cr.split(separator: "/").last.flatMap({ Int($0) }),
              let etag = h.value(forHTTPHeaderField: "ETag") else { return nil }
        return Identity(etag: etag, size: total)
    }

    /// Make `id` the identity of the remote file; if it differs from the stored one, drop every range.
    private func adopt(_ id: Identity) {
        let old = lock.withLock { s -> Identity? in let o = s.id; s.id = id; return o }
        guard old != id else { return }
        if old != nil {
            dropRanges()
            lock.withLock { $0.dropped += 1 }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.invalidated, object: nil) }
        }
        try? JSONEncoder().encode(id).write(to: dir.appending(path: "id.json"), options: .atomic)
    }

    private func file(_ r: (Int, Int)) -> URL { dir.appending(path: "r\(r.0)-\(r.1)") }

    func read(_ r: (Int, Int)) -> (Data, Identity)? {
        guard let id = lock.withLock({ $0.id }), let data = try? Data(contentsOf: file(r)), data.count == r.1 - r.0 + 1 else {
            lock.withLock { $0.misses += 1 }
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file(r).path)  // last viewed
        lock.withLock { $0.hits += 1; $0.hitBytes += data.count }
        return (data, id)
    }

    /// Keep a full 206 answer for the range; a response from a different file than the cached one drops the cache first.
    func write(_ r: (Int, Int), _ data: Data, _ h: HTTPURLResponse) {
        guard h.statusCode == 206, let id = Self.identity(h), data.count == r.1 - r.0 + 1, data.count <= Self.maxEntry else { return }
        adopt(id)
        try? data.write(to: file(r), options: .atomic)
        let n = lock.withLock { $0.writes += 1; return $0.writes }
        if n % 25 == 0 { prune() }
    }

    private func prune() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []).filter { $0.lastPathComponent.hasPrefix("r") }
        var rows = files.compactMap { f -> (URL, Int, Date)? in
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
            return (f, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = rows.reduce(0) { $0 + $1.1 }
        while total > Self.capBytes, !rows.isEmpty { let r = rows.removeFirst(); try? FileManager.default.removeItem(at: r.0); total -= r.1 }
    }

    private func dropRanges() {
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        where f.lastPathComponent.hasPrefix("r") { try? FileManager.default.removeItem(at: f) }
    }
    private func drop() { try? FileManager.default.removeItem(at: dir); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
}

/// Answers ranged GETs for the stream URL from `TileCache` when it has the range, else forwards them (unchanged) and keeps
/// the answer. Only registered on NetMeter's session, and only when `TileCache.enabled`.
final class TileCacheProtocol: URLProtocol {
    private var fetch: URLSessionDataTask?
    override class func canInit(with request: URLRequest) -> Bool { TileCache.handles(request) }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let range = TileCache.range(request), let url = request.url else { return client?.urlProtocol(self, didFailWithError: URLError(.badURL)) ?? () }
        if let (data, id) = TileCache.shared.read(range) {
            let h = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Range": "bytes \(range.0)-\(range.1)/\(id.size)", "Content-Length": String(data.count),
                "ETag": id.etag, "Content-Type": "application/octet-stream", "Accept-Ranges": "bytes"])!
            client?.urlProtocol(self, didReceive: h, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        fetch = NetMeter.shared.rawSession.dataTask(with: request) { [self] data, resp, err in
            if let err { return client?.urlProtocol(self, didFailWithError: err) ?? () }
            if let h = resp as? HTTPURLResponse {
                if let data { TileCache.shared.write(range, data, h) }
                client?.urlProtocol(self, didReceive: h, cacheStoragePolicy: .notAllowed)
            }
            if let data { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        }
        fetch?.resume()
    }

    override func stopLoading() { fetch?.cancel() }
}
