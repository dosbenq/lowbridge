import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgeRegions
import os
import QuartzCore

/// NAV-17: the road under a car with no planned route when no region graph answers (none installed, or the car is outside it). Free drive
/// (LB-046: the speed limit, signs and warnings of the road ahead) runs on a small join of the graph cells around the car instead of a
/// region graph: the cell it is in, and the neighbours it is near or heading to (`CellWindowPolicy`, tested in the engine package).
///
/// Memory (NAV-1: cells are heavy; one local cell is at most 5.7 MB stored): at most four cells joined, in a scratch-mapped graph; the
/// previous window is let go when the next one arrives. A cell is fetched through the shared cell cache (`CellSource`), so a road driven
/// before costs no network. The cells two windows ahead are fetched to the disk cache only (`prefetchAhead`), never decoded.
/// Builds happen on a queue of their own: the main thread only matches fixes on the graph it holds.
///
/// `-nocells YES` turns it off, as for routes (`CellDirections.enabled`).
@MainActor
final class CellFreeDrive {
    /// A joined window and what runs on it. Edge ids belong to this graph alone: a new window gets a new matcher and horizon.
    struct Window {
        let graph: CellWindowGraph
        let matcher: MapMatcher
        let ahead: AheadGuidance
    }
    struct Source { let graph: Graph, road: RoadMatch?, ahead: AheadGuidance, matcher: MapMatcher }

    private(set) var window: Window?
    private var recent: [GPSFix] = []
    private var vehicleKey = ""  // the profile the window's matcher was last given
    private let worker = Worker()
    /// For the results: windows built, and the worst time from the request to the swap.
    private(set) var builds = 0

    init() { worker.deliver = { [weak self] w, m, gen in Task { @MainActor in self?.install(w, m, gen) } } }

    /// Matches `fix` on the window, asking for a new one when the car nears the edge of this one. nil until the first window is ready
    /// (the first cell is fetched, joined and indexed in the background: a few seconds on a cold start, none when it is cached).
    func fix(_ fix: GPSFix, vehicle: Vehicle?) -> Source? {
        recent.append(fix); if recent.count > 8 { recent.removeFirst() }
        worker.request(lat: fix.lat, lon: fix.lon, course: fix.course_deg ?? -1, speed: fix.speed_mps ?? -1, held: window?.graph.tiles ?? [])
        guard let w = window else { return nil }
        let key = String(describing: vehicle)
        if key != vehicleKey { vehicleKey = key; w.matcher.vehicle = vehicle }
        return Source(graph: w.matcher.graph, road: w.matcher.update(fix), ahead: w.ahead, matcher: w.matcher)
    }

    /// Lets go of the window and its cells (free drive ended, or a route's own graph is taking the memory).
    func release() {
        guard window != nil || !recent.isEmpty else { return }
        worker.release()
        window = nil; recent = []
    }

    private func install(_ g: CellWindowGraph, _ m: MapMatcher, _ gen: Int) {
        guard worker.isCurrent(gen) else { return }  // released while it was being built
        for f in recent { _ = m.update(f) }  // the new matcher starts where the car has been, not cold
        window = Window(graph: g, matcher: m, ahead: AheadGuidance(graph: g.engine.graph)); vehicleKey = ""
        builds += 1
    }

    // MARK: the queue

    private final class Worker: @unchecked Sendable {
        var deliver: (@Sendable (CellWindowGraph, MapMatcher, Int) -> Void)?
        private let queue = DispatchQueue(label: "app.lowbridge.cellfree", qos: .userInitiated)  // as CellDirections: .utility starved on a loaded Mac
        private let lock = NSLock()
        private var latest: (lat: Double, lon: Double, course: Double?, speed: Double?, held: Set<CellTile>)?
        private var running = false, generation = 0, retryAt = 0.0
        private var win: CellWindow?  // under `lock`
        private var held = Set<CellTile>()  // queue only: what the delivered window was made of
        private let cache = CellSource.makeCache()
        private var prefetch: Task<Void, Never>?
        private var prefetched = Set<CellTile>()

        func request(lat: Double, lon: Double, course: Double, speed: Double, held: Set<CellTile>) {
            lock.lock(); defer { lock.unlock() }
            latest = (lat, lon, course >= 0 ? course : nil, speed >= 0 ? speed : nil, held)
            guard !running, CellDirections.enabled, CACurrentMediaTime() >= retryAt else { return }
            // cheap test on the caller's thread: nothing to do while the held window still covers what is wanted
            if let w = win, !held.isEmpty, !w.policy.needsRebuild(wanted: w.wanted(lat: lat, lon: lon, heading_deg: course >= 0 ? course : nil,
                                                                                    speed_mps: speed >= 0 ? speed : nil, held: held), held: held) { return }
            running = true
            let gen = generation
            NSLog("CELL_FREE requested at %.4f,%.4f (window %@)", lat, lon, win == nil ? "none" : "held")
            queue.async { [self] in loop(gen) }
        }

        func release() {
            lock.lock(); generation += 1; latest = nil; win = nil; lock.unlock()
            queue.async { [self] in held = []; prefetched = [] }
            prefetch?.cancel(); prefetch = nil
        }

        func isCurrent(_ gen: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return gen == generation }

        private func loop(_ gen: Int) {
            NSLog("CELL_FREE worker started")
            defer { lock.lock(); running = false; lock.unlock() }
            for _ in 0..<6 {
                lock.lock(); let req = latest, ok = gen == generation; lock.unlock()
                guard ok, let r = req else { return }
                do {
                    lock.lock(); var current = win; lock.unlock()
                    if current == nil {
                        let store = try CellStore(fetcher: CellSource(cache: cache))
                        store.maxCached = 6
                        store.scratchDirectory = FileManager.default.temporaryDirectory
                        current = try CellWindow(store: store)
                        lock.lock(); if gen == generation { win = current }; lock.unlock()
                    }
                    guard let w = current else { return }
                    let want = w.wanted(lat: r.lat, lon: r.lon, heading_deg: r.course, speed_mps: r.speed, held: held)
                    if want.isEmpty { return }  // no cell here (the sea, outside the US)
                    if !held.isEmpty && !w.policy.needsRebuild(wanted: want, held: held) { return }
                    guard let g = try w.build(want) else { return }
                    let m = g.engine.makeMatcher()  // builds the snap index here, not on the main thread
                    lock.lock(); let still = gen == generation; lock.unlock()
                    guard still else { return }
                    held = g.tiles
                    NSLog("CELL_FREE window %d cells %@: fetch %.2f s, decode %.2f s, join %.2f s, total %.2f s, %d nodes %d edges, %d MB read, resident %.0f MB",
                          g.tiles.count, g.tiles.sorted().map { "\($0.x)/\($0.y)" }.joined(separator: " "), g.fetch_s, g.decode_s, g.join_s, g.total_s,
                          g.stats.nodes, g.stats.edges, w.store.fetchedBytes >> 20, Self.residentMB())
                    deliver?(g, m, gen)
                    prefetchAhead(w, r.lat, r.lon, r.course, r.speed)
                } catch {
                    NSLog("CELL_FREE failed %@", "\(error)")
                    lock.lock(); retryAt = CACurrentMediaTime() + 20; lock.unlock()  // no connection: ask again in 20 s, not on every fix
                    return
                }
            }
        }

        /// Fetches the cells 20 to 45 km ahead into the disk cache (compressed, not decoded), one at a time and only while the car moves.
        private func prefetchAhead(_ w: CellWindow, _ lat: Double, _ lon: Double, _ course: Double?, _ speed: Double?) {
            guard let c = course, (speed ?? 0) >= 8 else { return }
            var tiles: [CellTile] = []
            for km in [22.0, 40.0] {
                let r = c * .pi / 180
                let t = cellTile(lat: lat + km * 1000 * cos(r) / 110_574, lon: lon + km * 1000 * sin(r) / (111_320 * cos(lat * .pi / 180)), zoom: w.zoom)
                if !held.contains(t), !prefetched.contains(t), w.store.index.exists("local", t.x, t.y) { tiles.append(t); prefetched.insert(t) }
            }
            guard !tiles.isEmpty else { return }
            let cache = cache, index = w.store.index
            prefetch?.cancel()
            prefetch = Task.detached(priority: .background) {
                let archive = CellSource(cache: cache).archive
                var bytes = 0
                for t in tiles {
                    guard !Task.isCancelled, let row = index.row("local", t.x, t.y), let d = try? await archive.file(row.key + ".cell.xz") else { break }
                    bytes += d.count
                }
                NSLog("CELL_FREE_PREFETCH %d cells ahead, %.1f MB", tiles.count, Double(bytes) / 1e6)
            }
        }

        static func residentMB() -> Double {
            var info = mach_task_basic_info(), count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
            let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: 1) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
            return r == KERN_SUCCESS ? Double(info.resident_size) / 1e6 : 0
        }
    }
}
