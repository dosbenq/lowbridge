import Foundation
import LowbridgeRegions
import LowbridgeSearch

/// search-bench PACK_DIR --eval CASES.jsonl OUT.jsonl [limit]: the same evaluation through `PlaceFinder`, as the app searches the US set.
/// PACK_DIR is the output of `us_search.py pack` (`search.pmtiles`, `manifest.json`). Environment: SHARD_CACHE (cache folder, kept between
/// runs; default a new one), INSTALLED (a region's index file), ADDRESSES (folder or address of the address layers). `ms` is the wall time with the shards on disk (warm), `first_ms` with whatever
/// the cache held before, unpacking included but no network.
/// PACK_DIR may also be the https address of a published set (`<bucket>/search/<version>`): range reads, as the app does.
enum USBench {
    struct HTTPSource: ByteSource {
        let url: URL
        func read(offset: UInt64, length: Int) async throws -> Data {
            var r = URLRequest(url: url)
            r.setValue("bytes=\(offset)-\(offset + UInt64(length) - 1)", forHTTPHeaderField: "Range")
            r.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let (d, resp) = try await URLSession.shared.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 206 else { throw URLError(.badServerResponse) }
            return d
        }
    }

    /// Bytes and reads that would have been requests, over every source.
    final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = 0, reads = 0
        func add(_ n: Int) { lock.withLock { bytes += n; reads += 1 } }
        func take() -> (bytes: Int, reads: Int) { lock.withLock { defer { bytes = 0; reads = 0 }; return (bytes, reads) } }
    }
    static let meter = Meter()
    struct Metered: ByteSource {
        let inner: ByteSource
        func read(offset: UInt64, length: Int) async throws -> Data { let d = try await inner.read(offset: offset, length: length); meter.add(d.count); return d }
    }

    /// `cold`: a new, empty cache. Environment MANIFESTS="<search version>,<address version>": use the manifests bundled in the app for these.
    static func finder(_ pack: String, cold: Bool = false) -> PlaceFinder {
        let env = ProcessInfo.processInfo.environment
        let dir = (cold ? nil : env["SHARD_CACHE"].map { URL(fileURLWithPath: $0) }) ?? FileManager.default.temporaryDirectory.appending(path: "shards-\(UUID().uuidString)")
        let cache = TileDiskCache(directory: dir, limitBytes: Int64(env["SHARD_CACHE_MB"].flatMap { Int64($0) } ?? 4000) << 20)
        @Sendable func open(_ root: String, _ name: String) -> ByteSource {
            if root.hasPrefix("https://"), let u = URL(string: root) { return Metered(inner: HTTPSource(url: u.appending(path: name))) }
            return Metered(inner: FileByteSource(url: URL(fileURLWithPath: root).appending(path: name)))
        }
        let versions = (env["MANIFESTS"] ?? "").split(separator: ",").map(String.init)
        let layers = env["ADDRESSES"].map { root in AddressLayers(version: "bench-addresses", cache: cache, bundled: versions.count > 1 ? BundledManifests.addresses(versions[1]) : nil) { open(root, $0) } }
        return PlaceFinder(archive: ShardArchive(version: "bench", cache: cache, bundled: versions.first.flatMap(BundledManifests.search)) { open(pack, $0) }, addresses: layers)
    }

    static func eval(_ pack: String, cases: String, out path: String, limit: Int) async throws {
        // COLD=1: an empty cache for every query, so `first_ms` and `bytes` are those of a first search (manifests included, unless bundled)
        let cold = ProcessInfo.processInfo.environment["COLD"] == "1"
        var f = finder(pack)
        if let i = ProcessInfo.processInfo.environment["INSTALLED"] { await f.setInstalled(path: i) }
        if !cold { _ = try await f.archive?.manifest() }
        var out = Data()
        for line in try String(contentsOfFile: cases, encoding: .utf8).split(separator: "\n") {
            let c = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            let q = SearchQuery(text: c["q"] as! String, focus: (c["focus"] as? [Double]).map { Coordinate(lat: $0[0], lon: $0[1]) }, limit: limit)
            if cold {
                if let d = f.cacheDirectory { try? FileManager.default.removeItem(at: d) }
                f = finder(pack, cold: true)
            }
            _ = meter.take()
            func timed() async throws -> (PlaceFinder.Answer, Double) {
                let t = DispatchTime.now().uptimeNanoseconds
                let a = try await f.search(q)
                return (a, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
            }
            var rec: [String: Any] = ["id": c["id"]!]
            do {
                let (first, took) = try await timed()
                rec["bytes"] = meter.take().bytes
                rec["first_ms"] = took; rec["fetched"] = first.fetched; rec["shards"] = first.shards
                rec["ms"] = first.fetched == 0 ? took : try await timed().1   // warm: with every shard it needs on disk
                rec["results"] = first.results.map(json)
            } catch { rec["ms"] = 0.0; rec["results"] = [Any](); rec["error"] = "\(error)" }
            out += try JSONSerialization.data(withJSONObject: rec, options: [.sortedKeys]) + Data("\n".utf8)
        }
        try out.write(to: URL(fileURLWithPath: path))
    }

    static func json(_ x: SearchResult) -> [String: Any] {
        var d: [String: Any] = ["name": x.name, "context": x.context, "kind": x.kind.rawValue, "lat": x.location.lat, "lon": x.location.lon, "osm": x.osm]
        if let p = x.poi { d["poi"] = [p.amenity ?? "", p.shop ?? "", p.cuisine ?? "", p.brand ?? "", p.tourism ?? ""] }
        if let c = x.category { d["category"] = c }
        return d
    }

    /// search-bench PACK_DIR --ask LAT,LON "query"...: prints the results, cold and warm times of each. "@LAT,LON" asks for the address there.
    static func ask(_ pack: String, _ at: String, _ queries: [String]) async throws {
        let f = finder(pack)
        if let i = ProcessInfo.processInfo.environment["INSTALLED"] { await f.setInstalled(path: i) }
        func point(_ s: String) -> Coordinate? { let p = s.split(separator: ",").compactMap { Double($0) }; return p.count == 2 ? Coordinate(lat: p[0], lon: p[1]) : nil }
        for text in queries {
            if text.hasPrefix("@"), let c = point(String(text.dropFirst())) {
                let t = DispatchTime.now().uptimeNanoseconds
                let r = try await f.address(at: c)
                print("\n\(text): \(r.map { "\($0.name), \($0.context), \(Int($0.distanceM ?? 0)) m" } ?? "none")  \((DispatchTime.now().uptimeNanoseconds - t) / 1_000_000) ms"); continue
            }
            _ = meter.take()
            var times: [Double] = [], last: PlaceFinder.Answer?, firstFetched = 0, used = (bytes: 0, reads: 0)
            for n in 0..<21 {
                let t = DispatchTime.now().uptimeNanoseconds
                last = try await f.search(SearchQuery(text: text, focus: point(at), limit: 6))
                times.append(Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6)
                if n == 0 { firstFetched = last!.fetched; used = meter.take() }
            }
            let cold = times.removeFirst(), a = last!; times.sort()
            print("\n\(text)  [first \(Int(cold)) ms, fetched \(firstFetched), \(used.reads) reads, \(String(format: "%.2f", Double(used.bytes) / 1e6)) MB; warm median \(String(format: "%.0f", times[10])) ms, max \(String(format: "%.0f", times.last!)) ms, \(a.shards) shards\(a.isComplete ? "" : ", INCOMPLETE")]")
            for r in a.results { print("  \(r.name) | \(r.context) | \(r.kind.rawValue)\(r.distanceM.map { String(format: " | %.1f km", $0 / 1000) } ?? "")") }
        }
        print("\nfetched \(f.archive?.stats.network ?? 0) files, \(String(format: "%.1f", Double(f.archive?.stats.networkBytes ?? 0) / 1e6)) MB")
    }
}
