import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeTripPlanner
import QuartzCore

/// Owns the engine. Load, snap-index build and every route run on one serial background queue
/// (the engine's snap index is built lazily and is not safe to touch from two threads).
final class RouteService: @unchecked Sendable {
    static var graphURL: URL { DataFiles.url(.graph) }
    private let queue = DispatchQueue(label: "app.lowbridge.route", qos: .userInitiated)
    static var speedsURL: URL { DataFiles.url(.speeds) }  // LB-023: learned costs when present
    private(set) var engine: Engine?  // read by along-route search (the engine serialises its own requests)
    private var learned: RouteOptions?

    private func run<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }

    /// Opens the graph and builds the snap index. Returns (load ms, snap index ms).
    /// `progress` gets the fraction of the snap index built, from the engine queue (#182).
    func load(progress: @escaping @Sendable (Double) -> Void) async -> Result<(Double, Double), Error> {
        await run { [self] in
            do {
                let t0 = CACurrentMediaTime()
                let hasSpeeds = FileManager.default.fileExists(atPath: Self.speedsURL.path)
                let e = try Engine(graphPath: Self.graphURL.path, speedsPath: hasSpeeds ? Self.speedsURL.path : nil)
                // Opt-in only (`-learned YES`): the speeds file is a placeholder and changes route choice.
                learned = hasSpeeds && UserDefaults.standard.bool(forKey: "learned") ? try? JSONDecoder().decode(RouteOptions.self, from: Data(#"{"cost_model":"learned"}"#.utf8)) : nil
                let t1 = CACurrentMediaTime()
                e.prepare(progress: progress)
                engine = e
                return .success(((t1 - t0) * 1000, (CACurrentMediaTime() - t1) * 1000))
            } catch { return .failure(error) }
        }
    }

    /// Drops the engine (and with it the mapped graph) once every request already queued has finished (#133).
    func close() async { await run { [self] in engine = nil; learned = nil } }

    /// A map matcher on the loaded graph (LB-049); it is used from the main actor from then on.
    func matcher() async -> MapMatcher? { await run { [self] in engine?.makeMatcher() } }

    /// Set to cancel a request: one still waiting in the queue is skipped, one running stops within a few ms (#155; the engine polls it).
    typealias Cancel = CancelToken

    /// The region graph can be asked about these points: it is open and they are all inside its bounding box.
    func covers(_ points: [CLLocationCoordinate2D]) async -> Bool {
        await run { [self] in
            guard let e = engine else { return false }
            guard let b = (e.graph.metadata["bbox"] as? [NSNumber])?.map(\.doubleValue), b.count == 4 else { return true }
            return points.allSatisfy { $0.longitude >= b[0] && $0.latitude >= b[1] && $0.longitude <= b[2] && $0.latitude <= b[3] }
        }
    }

    /// The request both the region graph and the graph cells are asked with.
    func request(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, vehicle: Vehicle?, options: RouteOptions?, heading: Double?, via: [Coordinate]) -> RouteRequest {
        var req = RouteRequest(origin: Coordinate(lat: a.latitude, lon: a.longitude), destination: Coordinate(lat: b.latitude, lon: b.longitude))
        req.vehicle = vehicle
        req.start_heading_deg = heading
        req.waypoints = via.isEmpty ? nil : via
        req.options = options ?? RouteOptions(); req.options?.lane_corridors = true
        req.options?.arrive_curb_side = true  // every trip: the engine changes the end only where the side of a wide road matters (curb-side.md)
        req.departure_time = ISO8601DateFormatter().string(from: Date())  // NAV-3: typical speeds at this hour
        if let t = DepartureOverride.shared.iso { req.departure_time = t }  // NAV-22: depart-at / arrive-by
        return req
    }

    /// Returns the response and the wall time in ms (queueing and conversion included). Nil response: cancelled or no engine.
    func route(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, vehicle: Vehicle? = nil, options: RouteOptions? = nil, heading: Double? = nil, via: [Coordinate] = [],
               alternatives: Int = 0, traffic: TrafficOverlay? = nil, cancel: Cancel? = nil) async -> (RouteResponse?, Double) {
        await run { [self] in
            if cancel?.isCancelled == true { return (nil, 0) }
            let t0 = CACurrentMediaTime()
            var req = RouteRequest(origin: Coordinate(lat: a.latitude, lon: a.longitude),  // units default to imperial
                                   destination: Coordinate(lat: b.latitude, lon: b.longitude))
            req.vehicle = vehicle
            req.start_heading_deg = heading
            req.waypoints = via.isEmpty ? nil : via
            req.traffic = traffic  // LB-199: live speeds for this request only
            req.departure_time = ISO8601DateFormatter().string(from: Date())  // NAV-3: typical speeds at this hour
            if let t = DepartureOverride.shared.iso { req.departure_time = t }  // NAV-22
            var o = options  // the avoid options, with the learned cost model on top when it is enabled
            if let l = learned { if o == nil { o = l } else { o!.cost_model = l.cost_model } }
            req.options = o
            if alternatives > 0 { req.options = req.options ?? RouteOptions(); req.options?.alternatives = alternatives }
            req.options = req.options ?? RouteOptions(); req.options?.lane_corridors = true  // LB-068: lane geometry for the lane stage
            req.options?.arrive_curb_side = true  // as in `request` above
            let resp = engine?.route(req, cancel: cancel)
            return (resp, (CACurrentMediaTime() - t0) * 1000)
        }
    }

    /// A drive time for a card or a place: given up as soon as the task that asked is cancelled, so what the driver taps
    /// next never waits behind it.
    func quote(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D, vehicle: Vehicle?, options: RouteOptions?) async -> RouteResponse? {
        let cancel = Cancel()
        return await withTaskCancellationHandler {
            await route(a, b, vehicle: vehicle, options: options, cancel: cancel).0
        } onCancel: {
            cancel.cancel()
        }
    }
}

/// A stop between the start and the destination (LB-051); `name` is spoken on arrival.
struct Stop: Identifiable, Equatable {
    let id = UUID()
    var coord: CLLocationCoordinate2D, name: String
    /// NAV-25: for a stop added from the along-route sheet: the minutes it added when it was chosen and its category icon (SF Symbol).
    var addedMin: Double? = nil, symbol: String? = nil
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func waypoint(number: Int? = nil) -> Coordinate { Coordinate(lat: coord.latitude, lon: coord.longitude, name: name, number: number) }
}

/// Camera request for the map: fit these coordinates (one coordinate zooms in on it).
struct CameraCommand: Equatable {
    var id: Int
    var coords: [CLLocationCoordinate2D]
    var flySeconds = 0.0  // > 0: slow animated fly-over of coords[0] (fps test)
    var bottom: CGFloat? = nil  // NAV-22: points the route panel covers at the bottom (nil: 45% of the map)
    var zoom: Double? = nil  // set: centre `coords[0]` at this zoom (Back puts the map where it was)
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}
