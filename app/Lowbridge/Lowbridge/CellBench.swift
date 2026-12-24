import Foundation
import LowbridgeEngine
import LowbridgeRegions
import os

/// WW-7 measuring mode (`-cellBench YES`): routes three trips (cross-town, Durham to Charlotte, Durham to Asheville) from graph cells and
/// writes fetch, decode, join and route time and peak memory to Documents/ww7-cell-bench.json (rewritten after each pass; `"finished": true`
/// at the end). No routing UI, no voice. `-cellTrip n` runs one trip, `-cellConfig` picks the corridor rule.
///
/// Where the cells come from: by default the folder Documents/cells-bench, so fetch is a disk read. With `-cellSource net` they come
/// through `CellSource`, the streamed map's reader and cache on the R2 bucket, in three passes: cold (cache emptied, everything over the
/// network), disk (files cached, nothing decoded) and warm (cells decoded). xz is decoded by the region downloads' `StreamDecoder`.
///
/// Trips 5 to 8 are long trips for the US set, with `-cellConfig auto,end4,pop30,long100` (results/nav/NAV-1.md).
/// Trips 3 and 4 are metro trips for the US set (`-cellversion us-20261215-v1`), where peak memory is largest. `-cellLowmem YES` maps decoded
/// cells and the joined graph from temporary files, as Directions does. `-cellCalm YES` asks as the Beginner level does (ND-6b), with the app's
/// free-memory check, so its peak compares with the same trip without it.
enum CellBench {
    static var requested: Bool { UserDefaults.standard.bool(forKey: "cellBench") }
    static var root: URL { URL.documentsDirectory.appending(path: "cells-bench") }
    static var output: URL { URL.documentsDirectory.appending(path: "ww7-cell-bench.json") }

    static let trips: [(name: String, o: Coordinate, d: Coordinate)] = [
        ("cross-town (Duke Hospital to Southpoint)", Coordinate(lat: 36.0073, lon: -78.9370), Coordinate(lat: 35.9060, lon: -78.9460)),
        ("Durham to Charlotte", Coordinate(lat: 35.9940, lon: -78.8986), Coordinate(lat: 35.2271, lon: -80.8431)),
        ("Durham to Asheville", Coordinate(lat: 35.9940, lon: -78.8986), Coordinate(lat: 35.5951, lon: -82.5515)),
        ("Dallas to Fort Worth", Coordinate(lat: 32.7767, lon: -96.7970), Coordinate(lat: 32.7555, lon: -97.3308)),
        ("New York: JFK to Newark", Coordinate(lat: 40.6413, lon: -73.7781), Coordinate(lat: 40.7357, lon: -74.1724)),
        ("Seattle to Miami", Coordinate(lat: 47.6062, lon: -122.3321), Coordinate(lat: 25.7617, lon: -80.1918)),
        ("New York to Los Angeles", Coordinate(lat: 40.7580, lon: -73.9855), Coordinate(lat: 34.0522, lon: -118.2437)),
        ("Chicago to Denver", Coordinate(lat: 41.8781, lon: -87.6298), Coordinate(lat: 39.7392, lon: -104.9903)),
        ("Durham to Boston", Coordinate(lat: 35.9940, lon: -78.8986), Coordinate(lat: 42.3601, lon: -71.0589)),
    ]

    /// The region downloads' streaming decoder, used as the store's xz decoder.
    static func decode(_ d: Data) throws -> Data {
        guard d.count >= 6, d.prefix(6) == Data([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) else { return d }
        let dec = try StreamDecoder(.xz)
        var out = Data()
        out.reserveCapacity(d.count * 4)
        try dec.write(d, finish: true) { out.append(contentsOf: $0) }
        return out
    }

    /// Physical footprint (what iOS counts against the app) in MB.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    static func write(_ report: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: output, options: .atomic) }
    }

    static func runIfRequested() {
        if UserDefaults.standard.bool(forKey: "cellBenchCleanup") { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: output); try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "cellbenchcache")); return }
        guard requested else { return }
        Thread.detachNewThread { run() }
    }

    static func run() {
        let d = UserDefaults.standard
        let cfg = CorridorConfig(parsing: d.string(forKey: "cellConfig") ?? "auto,end4,pop30")
        var report: [String: Any] = ["story": "WW-7", "config": cfg.description, "model": machine(), "system": ProcessInfo.processInfo.operatingSystemVersionString,
                                     "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled, "thermalStart": "\(ProcessInfo.processInfo.thermalState.rawValue)", "finished": false]
        var results: [[String: Any]] = []
        do {
            Thread.sleep(forTimeInterval: d.double(forKey: "cellSettle"))  // `-cellSettle 20`: let the map finish loading, so the baseline is the app at rest
            report["baseline_footprint_mb"] = footprintMB()  // the app before any cell is read
            let net = d.string(forKey: "cellSource") == "net"
            let cache = TileDiskCache(directory: URL.cachesDirectory.appending(path: "cellbenchcache", directoryHint: .isDirectory), limitBytes: 300 << 20)  // its own: a cold pass empties it
            var source: CellSource?
            func open() throws -> CellRouter {
                let store: CellStore
                if net {
                    let s = CellSource(cache: cache)
                    source = s
                    store = try CellStore(fetcher: s, decode: decode)
                } else { store = try CellStore(fetcher: FileCellFetcher(root: root), decode: decode) }
                if d.bool(forKey: "cellLowmem") { store.scratchDirectory = FileManager.default.temporaryDirectory }
                let r = CellRouter(store: store, config: cfg)
                if d.bool(forKey: "cellCalm") { r.availableMemory = { let n = os_proc_available_memory(); return n > 0 ? n : nil } }  // 0 in the simulator
                if cfg.long != nil, let u = Bundle.main.url(forResource: "us-highways.lbsk", withExtension: "xz", subdirectory: "MapAssets") { r.skeleton = try CellSkeleton(data: Data(contentsOf: u)) }
                return r
            }
            if net { report["source"] = "\(CellSource.baseURL.host() ?? "?") cells/\(CellSource.version)" }
            // peak footprint: a sampler thread reads it every 20 ms while a trip runs
            let peak = OSAllocatedUnfairLock(initialState: 0.0), running = OSAllocatedUnfairLock(initialState: true)
            Thread.detachNewThread { while running.withLock({ $0 }) { let f = footprintMB(); peak.withLock { $0 = max($0, f) }; Thread.sleep(forTimeInterval: 0.02) } }
            // `-cellTrip n` runs only trip n (0 cross-town, 1 Charlotte, 2 Asheville, 3 Dallas, 4 New York): a fresh launch per trip, so the peak is that trip's alone
            let only = d.string(forKey: "cellTrip").flatMap { Int($0) }
            for (i, t) in trips.enumerated() where only == nil || only == i {
                var router: CellRouter?
                for pass in net ? ["cold", "disk", "warm"] : ["cold", "warm"] {
                    if pass == "cold" { router = nil; if net { cache.clear() } }
                    if pass == "disk" { router = nil }
                    let start = footprintMB()
                    peak.withLock { $0 = start }
                    var req = RouteRequest(origin: t.o, destination: t.d)
                    req.departure_time = "2026-12-16T10:00:00-05:00"; req.options = RouteOptions(cost_model: "base")
                    if d.bool(forKey: "cellCalm") { req.options?.calm = true }
                    var row: [String: Any] = ["trip": t.name, "pass": pass]
                    do {
                        let o0 = CFAbsoluteTimeGetCurrent()
                        if router == nil { router = try open() }  // reads cells.json: over the network when cold
                        row["index_s"] = CFAbsoluteTimeGetCurrent() - o0
                        source?.archive.resetStats()
                        let (resp, st) = try router!.route(req)
                        if let n = source?.archive.stats { row["network_mb"] = Double(n.networkBytes) / 1e6; row["network_files"] = n.network }
                        row["status"] = resp.status; row["error"] = resp.error?.code ?? ""
                        row["duration_s"] = resp.route?.duration_s ?? -1; row["km"] = (resp.route?.distance_m ?? -1) / 1000
                        if let c = resp.route?.tradeoff { row["calm"] = c.chosen == "calm" ? c.summary : c.reason ?? c.chosen }
                        row["iterations"] = st.iterations; row["local_cells"] = st.localCells; row["hw_cells"] = st.hwCells; row["hw_level"] = st.hwLevel
                        row["fetched_mb"] = Double(st.fetchedBytes) / 1e6; row["fetched_files"] = st.fetchedFiles; row["decoded_mb"] = Double(st.decodedBytes) / 1e6
                        row["read_s"] = st.fetchSeconds; row["decode_s"] = st.decodeSeconds; row["join_s"] = st.joinSeconds; row["route_s"] = st.routeSeconds; row["total_s"] = st.totalSeconds
                        row["nodes"] = st.nodes; row["edges"] = st.edges; row["unknown_restrictions"] = st.unknownRestrictions
                    } catch { row["error"] = "\(error)" }
                    row["start_footprint_mb"] = start
                    row["peak_footprint_mb"] = peak.withLock { $0 }
                    row["end_footprint_mb"] = footprintMB()
                    results.append(row)
                    report["trips"] = results; report["thermalNow"] = "\(ProcessInfo.processInfo.thermalState.rawValue)"
                    write(report)
                }
            }
            running.withLock { $0 = false }
        } catch { report["error"] = "\(error)" }
        report["finished"] = true
        write(report)
    }

    static func machine() -> String {
        var s = utsname(); uname(&s)
        return withUnsafePointer(to: &s.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
    }
}
