import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeRegions
import LowbridgeTripPlanner
import os

/// Directions from the published graph cells of the US (docs/interfaces/graph_cells.md), for trips the installed region graph does not
/// cover. Cells are fetched as a trip needs them and kept in the cell cache, so a second request over the same roads needs no network.
///
/// One serial queue of its own: a trip that waits for a download never holds up a request on the region graph. `-nocells YES` turns it off.
final class CellDirections: @unchecked Sendable {
    static let shared = CellDirections()
    static var enabled: Bool { !UserDefaults.standard.bool(forKey: "nocells") }
    /// The rule gated on the US cells against whole-graph references. Highway cells of long trips come from the whole box between the two
    /// ends: the corridor option (`hwcor`) lost faster routes when measured and is off.
    /// Trips of 100 km and more are routed on a thinned graph (`long100`, results/nav/NAV-1.md): it needs `skeleton`.
    static let config = "auto,end4,pop30,long100"
    /// Longest trip, as the crow flies through the stops, that is planned with every road along the way in memory (measurements in PR 315): only trips
    /// the long-trip loop cannot take, for want of the skeleton or of a highway between the stops. Trips the installed region graph answers never come here.
    static let maxOrdinaryTripKm = 400.0

    enum Outcome {
        /// A route, and the engine over the graph its `edge_ids` belong to.
        case answer(RouteResponse, Engine)
        /// There is no route to give, and why.
        case refused(code: String, message: String)
        /// Cells were needed and could not be fetched.
        case offline
        case cancelled
    }

    let queue = DispatchQueue(label: "app.lowbridge.cellroute", qos: .userInitiated)
    var router: CellRouter?  // queue only
    private let cache = CellSource.makeCache()
    private let prefetcher = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }

    /// Kept when the router is released: the file is part of the app, and unpacking it again made the next plan wait. Queue only.
    private lazy var skeleton: CellSkeleton? = Self.readSkeleton()

    private static func readSkeleton() -> CellSkeleton? {
        guard let u = Bundle.main.url(forResource: "us-highways.lbsk", withExtension: "xz", subdirectory: "MapAssets") else { return nil }
        return try? CellSkeleton(data: Data(contentsOf: u))
    }

    private func open() throws -> CellRouter {
        if let r = router { return r }
        let store = try CellStore(fetcher: CellSource(cache: cache))
        store.maxCached = 48
        store.scratchDirectory = FileManager.default.temporaryDirectory
        let r = CellRouter(store: store, config: CorridorConfig(parsing: Self.config))
        if let k = skeleton { r.skeleton = k }
        r.maxTripKm = Self.maxOrdinaryTripKm
        r.availableMemory = { let n = os_proc_available_memory(); return n > 0 ? n : nil }  // 0 in the simulator
        if let u = Bundle.main.url(forResource: "cell-components", withExtension: "json", subdirectory: "MapAssets"),
           let t = try? CellConnectivity(json: Data(contentsOf: u)) { r.connectivity = t }
        router = r
        return r
    }

    /// One request of the trip solver (voice and typed trips), answered on the cell queue. Blocks: call it off the main thread
    /// and never from `queue`.
    func tripAnswer(_ req: RouteRequest, cancel: CancelToken) -> TripAnswer {
        prefetcher.withLock { $0?.cancel(); $0 = nil }
        return queue.sync { [self] in
            guard let r = try? open() else { return .none(code: "offline", message: "the roads for this trip could not be downloaded; check the connection") }
            return r.tripAnswer(req, cancel: cancel)
        }
    }

    /// `reroute`: the car left a route planned here. The roads already loaded for that route are tried first, so most reroutes need
    /// neither the network nor a new join.
    /// `early` gets the first stretch of a long trip as soon as it is known (CellFirstStretch.swift), `progress` how much of the trip's roads is read.
    func route(_ req: RouteRequest, reroute: Bool = false, cancel: CancelToken?, early: ((FirstStretch) -> Void)? = nil, progress: ((CellPlanProgress) -> Void)? = nil) async -> Outcome {
        prefetcher.withLock { $0?.cancel(); $0 = nil }  // the request gets the connection to itself
        return await run { [self] in
            if cancel?.isCancelled == true { return .cancelled }
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                let r = try open()
                var plain = req; plain.traffic = nil  // an overlay is for the graph it was matched on; a new join has other edge ids (NAV-2)
                r.progress = progress
                defer { r.progress = nil }
                var got = reroute ? try r.reroute(req, cancel: cancel) : nil
                if got == nil {
                    if let early, let f = try r.firstStretch(plain, cancel: cancel) { early(f) }
                    if RefuseRest.isOn {  // test-only (-cellRefuseFile)
                        NSLog("CELL_ROUTE refused too_many_roads (test file)")
                        return .refused(code: "too_many_roads", message: "Too many roads for this trip (test).")
                    }
                    got = try r.route(plain, cancel: cancel)
                }
                let (resp, st) = got!
                NSLog("CELL_ROUTE %@ %@ %.1f s, %d local + %d %@ cells, %d rounds, %.1f MB read%@", reroute ? "reroute" : "route", resp.route != nil ? "ok" : resp.error?.code ?? "error",
                      CFAbsoluteTimeGetCurrent() - t0, st.localCells, st.hwCells, st.hwLevel, st.iterations, Double(st.fetchedBytes) / 1e6, st.iterations == 0 ? " (loaded roads)" : "")
                if resp.error?.code == "cancelled" { return .cancelled }
                guard resp.route != nil, let e = r.lastEngine else { return .refused(code: resp.error?.code ?? "error", message: resp.error?.message ?? "") }
                return .answer(resp, e)
            } catch let e as RouteError {
                NSLog("CELL_ROUTE refused %@ %.1f s", e.code, CFAbsoluteTimeGetCurrent() - t0)
                if e.code == "cancelled" { return .cancelled }
                return .refused(code: e.code, message: e.message)
            } catch is CancellationError {
                return .cancelled
            } catch {
                NSLog("CELL_ROUTE failed %@", "\(error)")
                if cancel?.isCancelled == true { return .cancelled }
                if error is CellError {
                    return .refused(code: "cells_unreadable", message: "\(error)")
                }
                return .offline  // what is left is the fetcher's: no connection, a timeout, a server error
            }
        }
    }

    /// Fetches the local cells along a route into the cache, in driving order, while the driver is on their way: a reroute further on
    /// then does not wait for the network. One cell at a time; stops at the first failure or when another request starts.
    func prefetch(along line: [CLLocationCoordinate2D]) {
        guard !line.isEmpty else { return }
        let cache = cache
        let task = Task.detached(priority: .utility) {
            let archive = CellSource(cache: cache).archive
            guard let json = try? await archive.index(), let index = try? CellIndex(json: json), let zoom = index.levels["local"]?.zoom else { return }
            var seen = Set<CellTile>(), order: [CellTile] = []
            for c in line {
                let dlat = 3 / 110.574, dlon = 3 / (111.32 * cos(c.latitude * .pi / 180))
                for (y, x) in [(0.0, 0.0), (-dlat, -dlon), (-dlat, dlon), (dlat, -dlon), (dlat, dlon)] {
                    let t = cellTile(lat: c.latitude + y, lon: c.longitude + x, zoom: zoom)
                    if seen.insert(t).inserted, index.exists("local", t.x, t.y) { order.append(t) }
                }
            }
            var done = 0
            for t in order {
                if Task.isCancelled { break }
                guard let row = index.row("local", t.x, t.y), (try? await archive.file(row.key + ".cell.xz")) != nil else { break }
                done += 1
            }
            NSLog("CELL_PREFETCH %d of %d cells along the route are on the phone", done, order.count)
        }
        prefetcher.withLock { $0?.cancel(); $0 = task }
    }

    /// Lets go of the joined roads (the trip was cleared).
    func release() {
        prefetcher.withLock { $0?.cancel(); $0 = nil }
        queue.async { [self] in router = nil }
    }

    static func message(code: String, _ message: String, from: (Double, Double)? = nil, to: (Double, Double)? = nil) -> String {
        if code == "no_road_connection", let f = from, let t = to, let note = Landmass.noRoadNote(from: f, to: t) { return note }  // NAV-8
        switch code {
        case "trip_too_long": return "Trips this long aren't supported yet."
        case "too_many_roads": return "This trip has too many possible roads to plan in one go. Allow highways, or plan it in shorter parts."
        case "no_road_connection": return "No road connects these two places, so there is no driving route between them."
        case "no_road_nearby": return "No road within 500 m of the start or destination."
        case "no_route": return "No route found between these points."
        case "no_legal_route": return "No route found that is legal for this vehicle: \(message)"
        case "no_cells": return "There are no roads in the map data here."
        default: return "Couldn't work out a route for this trip. (\(code))"
        }
    }
    static let offlineMessage = "Can't get the roads for this trip. Check your internet connection and try again."
    static let offlineRerouteMessage = "You're off the route, and there's no connection to get roads for a new one. Drive on safely and follow the road signs."
}
