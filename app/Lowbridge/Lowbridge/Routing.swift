import CoreLocation
import Foundation
import LowbridgeEngine
import Observation
import QuartzCore

/// Owns the engine. Load, snap-index build and every route run on one serial background queue
/// (the engine's snap index is built lazily and is not safe to touch from two threads).
final class RouteService: @unchecked Sendable {
    static let graphURL = URL.documentsDirectory.appending(path: "north-carolina.graph")
    private let queue = DispatchQueue(label: "app.lowbridge.route", qos: .userInitiated)
    private var engine: Engine?

    private func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }

    /// Opens the graph and builds the snap index. Returns (load ms, snap index ms).
    func load() async -> Result<(Double, Double), Error> {
        await run { [self] in
            do {
                let t0 = CACurrentMediaTime()
                let e = try Engine(graphPath: Self.graphURL.path)
                let t1 = CACurrentMediaTime()
                e.prepare()
                engine = e
                return .success(((t1 - t0) * 1000, (CACurrentMediaTime() - t1) * 1000))
            } catch { return .failure(error) }
        }
    }

    /// Returns the response and the wall time in ms (queueing and conversion included).
    func route(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, vehicle: Vehicle? = nil) async -> (RouteResponse?, Double) {
        await run { [self] in
            let t0 = CACurrentMediaTime()
            var req = RouteRequest(origin: Coordinate(lat: a.latitude, lon: a.longitude),  // units default to imperial
                                   destination: Coordinate(lat: b.latitude, lon: b.longitude))
            req.vehicle = vehicle
            let resp = engine?.route(req)
            return (resp, (CACurrentMediaTime() - t0) * 1000)
        }
    }
}

/// Camera request for the map: fit these coordinates (one coordinate zooms in on it).
struct CameraCommand: Equatable {
    var id: Int
    var coords: [CLLocationCoordinate2D]
    var flySeconds = 0.0  // > 0: slow animated fly-over of coords[0] (fps test)
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

@MainActor @Observable
final class RouteModel {
    enum EngineState: Equatable { case loading, missing, failed(String), ready(String) }
    var engineState = EngineState.loading
    private(set) var here: CLLocationCoordinate2D?  // current (simulated) location: the default start
    var start: CLLocationCoordinate2D?            // placed by long-press
    var destination: CLLocationCoordinate2D?
    var destinationName: String?
    var route: Route?
    var line: [CLLocationCoordinate2D] = []
    var error: String?
    var busy = false
    /// What the driver is driving (LB-030); saved, sent with every route request, and a change re-routes.
    var vehicle = VehicleProfile.load() {
        didSet { vehicle.save(); if vehicle != oldValue, destination != nil { Task { await compute() } } }
    }
    var timing: String?                           // debug label
    var camera: CameraCommand?
    private(set) var overlayVersion = 0           // bumped when line or pins change; the map redraws only then
    private var nextPressIsStart = true
    private var seq = 0
    private let service = RouteService()

    var origin: CLLocationCoordinate2D? { start ?? here }
    /// Geometry index of the upcoming maneuver. No live position yet, so it is the first one after `depart`.
    var nextManeuverIndex: Int? { route.flatMap { $0.maneuvers.count > 2 ? $0.maneuvers[1].geometry_index : nil } }

    func load() async {
        guard FileManager.default.fileExists(atPath: RouteService.graphURL.path) else { engineState = .missing; return }
        switch await service.load() {
        case .failure(let e): engineState = .failed("\(e)")
        case .success(let (loadMs, indexMs)):
            engineState = .ready(String(format: "graph %.0f ms · snap index %.0f ms", loadMs, indexMs))
            // Debug launch arguments: `-route lat,lon,lat,lon` (repeatable screenshots),
            // `-fly <s>` / `-routeloop <s>` (fps test: camera fly-over, without / with routes running).
            let args = UserDefaults.standard
            if let p = args.string(forKey: "route")?.split(separator: ",").compactMap({ Double($0) }), p.count == 4 {
                start = .init(latitude: p[0], longitude: p[1]); destination = .init(latitude: p[2], longitude: p[3])
                nextPressIsStart = true; overlayVersion += 1
            }
            if destination != nil { await compute() }
            if args.double(forKey: "fly") > 0 { await flyTest(seconds: args.double(forKey: "fly"), routing: false) }
            if args.double(forKey: "routeloop") > 0 { await flyTest(seconds: args.double(forKey: "routeloop"), routing: true) }
        }
    }

    /// First long-press sets the start, the second the destination; the next one starts over.
    func longPress(_ c: CLLocationCoordinate2D) {
        overlayVersion += 1
        if nextPressIsStart {
            start = c; destination = nil; destinationName = nil; clearRoute()
        } else {
            destination = c; destinationName = nil
            Task { await compute() }
        }
        nextPressIsStart.toggle()
    }

    /// Location updates: keep only notable moves, so a stream of updates does not redraw SwiftUI.
    func setHere(_ c: CLLocationCoordinate2D) {
        if let h = here, abs(h.latitude - c.latitude) + abs(h.longitude - c.longitude) < 0.00005 { return }
        here = c
        if start == nil { overlayVersion += 1 }
    }

    func setDestination(_ c: CLLocationCoordinate2D, name: String?) {
        destination = c; destinationName = name; nextPressIsStart = true; overlayVersion += 1
        Task { await compute() }
    }

    func reset() {
        start = nil; destination = nil; destinationName = nil; nextPressIsStart = true; overlayVersion += 1; clearRoute()
    }

    func focus(_ m: Maneuver) {
        camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: [.init(latitude: m.location.lat, longitude: m.location.lon)])
    }

    private func clearRoute() { seq += 1; overlayVersion += 1; route = nil; line = []; error = nil; timing = nil; busy = false }

    func compute() async {
        guard let o = origin, let d = destination else {
            error = "No start yet: long-press the map to set one, or set a simulated location."
            return
        }
        guard case .ready = engineState else { return }  // load() routes once the engine is ready
        if !vehicle.missing.isEmpty {
            seq += 1; route = nil; line = []; overlayVersion += 1
            error = "Vehicle profile needs its \(vehicle.missing.joined(separator: " and ")) before routing."
            return
        }
        seq += 1
        let mine = seq
        busy = true; error = nil
        let (resp, wallMs) = await service.route(o, d, vehicle: vehicle.request)
        guard mine == seq, let resp else { return }  // a newer request replaced this one
        busy = false
        timing = String(format: "route %.0f ms (engine %.0f ms)", wallMs, resp.meta.compute_ms)
        if let r = resp.route {
            route = r
            line = r.geometry.coordinates.map { .init(latitude: $0[1], longitude: $0[0]) }
            camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: line)
        } else {
            route = nil; line = []
            error = Self.message(resp.error)
        }
        overlayVersion += 1
    }

    static func message(_ e: RouteError?) -> String {
        switch e?.code {
        case "out_of_region": return "Outside the loaded region: this map and road graph cover North Carolina only."
        case "no_road_nearby": return "No road within 500 m of the start or destination."
        case "no_route": return "No route found between these points."
        default: return "Routing failed: \(e?.message ?? "unknown error")"
        }
    }

    /// Debug: fly the camera slowly over the route start for `seconds`; with `routing`, route the current pair
    /// back to back off the main thread meanwhile. The fps meter (`-fps`) prints its readings to stdout.
    private func flyTest(seconds: Double, routing: Bool) async {
        guard let o = origin, let d = destination else { return }
        camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: [o], flySeconds: seconds)
        let end = CACurrentMediaTime() + seconds
        var n = 0, ok = 0, total = 0.0
        while CACurrentMediaTime() < end {
            guard routing else { try? await Task.sleep(for: .milliseconds(100)); continue }
            let (r, ms) = await service.route(o, d, vehicle: vehicle.request)
            n += 1; total += ms; ok += r?.route != nil ? 1 : 0
        }
        print(String(format: "flytest routing=%@: %d routes (%d ok) in %.1f s, mean %.1f ms", "\(routing)", n, ok, seconds, total / Double(max(n, 1))))
    }
}
