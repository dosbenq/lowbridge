import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgePlaces
import LowbridgeRegions
import Observation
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
            var o = options  // the avoid options, with the learned cost model on top when it is enabled
            if let l = learned { if o == nil { o = l } else { o!.cost_model = l.cost_model } }
            req.options = o
            if alternatives > 0 { req.options = req.options ?? RouteOptions(); req.options?.alternatives = alternatives }
            req.options = req.options ?? RouteOptions(); req.options?.lane_corridors = true  // LB-068: lane geometry for the lane stage
            let resp = engine?.route(req, cancel: cancel)
            return (resp, (CACurrentMediaTime() - t0) * 1000)
        }
    }
}

/// A stop between the start and the destination (LB-051); `name` is spoken on arrival.
struct Stop: Identifiable, Equatable {
    let id = UUID()
    var coord: CLLocationCoordinate2D, name: String
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func waypoint(number: Int? = nil) -> Coordinate { Coordinate(lat: coord.latitude, lon: coord.longitude, name: name, number: number) }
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
    /// `preparing`: the graph is open and the snap index is being built, `fraction` of it done (#182). Until the first
    /// progress report (`loading`, `preparing(0)`) and after a region reload the app shows "Preparing map"; the map itself renders meanwhile.
    enum EngineState: Equatable { case loading, preparing(Double), missing, failed(String), ready(String) }
    var engineState = EngineState.loading
    /// True from launch (or a region reload) until the engine can route.
    var isPreparing: Bool { if case .loading = engineState { return true }; if case .preparing = engineState { return true }; return false }
    /// A route was asked for while the map was still preparing; it is computed as soon as the engine is ready.
    private(set) var routeWaiting = false
    private(set) var here: CLLocationCoordinate2D?  // current (simulated) location: the default start
    var start: CLLocationCoordinate2D?            // placed by long-press
    var destination: CLLocationCoordinate2D?
    /// The destination's name; any change also clears `destinationCredit`.
    var destinationName: String? { didSet { if destinationName != oldValue { destinationCredit = nil } } }
    /// LB-084: credit line of a destination from Overture Maps Places ("Place data: Overture Maps Foundation, Foursquare").
    var destinationCredit: String?
    private var stopsReached = 0                  // stops dropped by reroutes: the spoken and shown numbers stay the trip's own (LB-105)
    var stops: [Stop] = []                        // in driving order
    var searching = false                         // the search field has focus: the route panel folds away so results show
    var addingStop = false                        // the next search result or long-press adds a stop
    var route: Route?
    var line: [CLLocationCoordinate2D] = []
    private(set) var routes: [Route] = []         // best route first, then alternatives (LB-050); empty while navigating
    private(set) var selected = 0                 // index of `route` in `routes`
    var error: String?
    var busy = false
    /// What the driver is driving (LB-030); saved, sent with every route request, and a change re-routes.
    var vehicle = VehicleProfile.load() {
        didSet { vehicle.save(); matcher?.vehicle = vehicle.request; if vehicle != oldValue, destination != nil { Task { await compute() } } }
    }
    /// Tolls, highways and ferries to avoid (LB-052); saved, sent with every route request, and a change re-routes.
    var avoid = AvoidOptions.load() {
        didSet { avoid.save(); if avoid != oldValue, destination != nil { Task { await compute() } } }
    }
    var timing: String?                           // debug label
    var camera: CameraCommand?
    private(set) var overlayVersion = 0           // bumped when line or pins change; the map redraws only then
    private var nextPressIsStart = true
    private var seq = 0
    @ObservationIgnored private var altsCancel: RouteService.Cancel?  // the background alternatives request (#145)
    private let service = RouteService()
    /// The engine over the joined graph cells the current route was planned on; nil while the route (if any) is the region graph's.
    /// Edge ids belong to one graph: the matcher, guidance and along-route search all follow this.
    @ObservationIgnored private var cellEngine: Engine?
    private(set) var busyNote: String?
    @ObservationIgnored private var cellCancel: RouteService.Cancel?
    @ObservationIgnored private var rerouteRetryAt = 0.0
    // Live guidance (LB-027): `progress` changes on every fix while navigating.
    private(set) var navigating = false
    private(set) var progress: GuidanceProgress?
    private(set) var rerouting = false
    private(set) var routeID = 0                                 // bumped whenever `route` is replaced
    let voice = VoiceGuide()                                     // spoken prompts (LB-028)
    @ObservationIgnored var onProgress: ((GuidanceProgress) -> Void)?  // CarPlay: called once per fix
    @ObservationIgnored private var tracker: MatchedRouteTracker?
    @ObservationIgnored private var matcher: MapMatcher?  // LB-049; nil until the engine is loaded
    @ObservationIgnored private var estimator = ArrivalEstimator()  // LB-053
    @ObservationIgnored private(set) var ahead: AheadGuidance?  // LB-047: what's ahead, read from the horizon; no view reads it yet (#71, #72)
    private(set) var arrival: Date?  // smoothed arrival time, updated every fix
    private(set) var speedBadge: SpeedBadge?  // LB-040: the limit in force and the GPS speed; nil where the limit is unknown or not navigating
    // Free drive (LB-046): the horizon without a route. `FreeDriveTrigger` (app/Guidance) says when it is on.
    private(set) var freeDrive = false                      // on: the limit, warnings and curve alerts of the most probable path
    private(set) var freeSigns: [RoadWarning] = []              // LB-099: signs and lights ahead, drawn on the map in free drive
    private(set) var freeSignal: (warning: RoadWarning, distance_m: Double)?  // LB-099: the next traffic light, for the pill
    private(set) var freeAlert: FreeDriveAlert?             // the chip: the nearest warning or curve ahead
    @ObservationIgnored private var freeTrigger = FreeDriveTrigger()
    @ObservationIgnored private var freeTimer: Task<Void, Never>?
    @ObservationIgnored private var freeCost = (n: 0, sum: 0.0, max: 0.0)
    @ObservationIgnored private var lastFix: (c: CLLocationCoordinate2D, t: Double)?  // the speed when CoreLocation has none
    static let freeRouteID = -1                             // the horizon's "route" id in free drive, apart from every route's
    /// LB-068: the lane moment the car is in (nil outside one), and whether its lanes are drawn.
    private(set) var laneStage: LaneStageState?
    @ObservationIgnored private var lanePlanner: LaneStagePlanner?
    /// Debug override of the lane confidence (`-laneConfidence 0.9`, for screenshots). nil in normal use: the stage then takes
    /// the confidence of the lane estimate below.
    @ObservationIgnored var laneConfidence: Double? = UserDefaults.standard.string(forKey: "laneConfidence").flatMap(Double.init)
    /// LB-091: the lane estimate (LB-069) for the car's position on the route: which lane (nil under 80%: unknown) and how sure.
    /// nil outside a lane stretch (no lane data here). Published when the lane or the confidence (to 1%) changes.
    private(set) var laneEstimate: LaneEstimate?
    @ObservationIgnored private var laneFeed: LaneFeed?
    @ObservationIgnored let laneMotion = LaneMotion()
    @ObservationIgnored private var laneCost = (n: 0, sum: 0.0, max: 0.0)
    /// `-laneFeed NO`: the estimator is off (for measuring what it costs).
    @ObservationIgnored private let laneFeedOn = UserDefaults.standard.object(forKey: "laneFeed") == nil || UserDefaults.standard.bool(forKey: "laneFeed")
    @ObservationIgnored private var offRoute = OffRouteDetector()  // two fixes over 40 m off the line
    /// LB-199: the live-traffic overlay of the current trip and when its speeds were observed (seconds since 1970); reroutes reuse it
    /// with its age updated. nil: typical speeds (no key, live traffic off, no network, or nothing matched).
    @ObservationIgnored private var traffic: (overlay: TrafficOverlay, observed: Double)?

    var origin: CLLocationCoordinate2D? { start ?? here }
    var engine: Engine? { cellEngine ?? service.engine }

    /// The route, the request it was made with and the part still ahead, for stops along the route (LB-063). nil without a route.
    var alongRoute: (route: Route, request: RouteRequest, from_m: Double)? {
        guard let r = route, r.edge_ids != nil, let a = r.geometry.coordinates.first, let b = r.geometry.coordinates.last else { return nil }
        var req = RouteRequest(origin: Coordinate(lat: a[1], lon: a[0]), destination: Coordinate(lat: b[1], lon: b[0]))
        req.vehicle = vehicle.request; req.options = avoid.request
        let done = navigating ? progress.map { max(r.distance_m - $0.remaining_m, 0) } ?? 0 : 0
        return (r, req, min(done, max(r.distance_m - 100, 0)))
    }
    /// Geometry index of the upcoming maneuver: from the live position while navigating, else the first after `depart`.
    var nextManeuverIndex: Int? {
        guard let r = route, r.maneuvers.count > 2 else { return nil }
        return r.maneuvers[min(progress?.step ?? 1, r.maneuvers.count - 1)].geometry_index
    }

    /// Opens the active region's graph and builds the snap index. False: nothing to route on (`engineState` says why).
    private func openEngine() async -> Bool {
        guard FileManager.default.fileExists(atPath: RouteService.graphURL.path) else { engineState = .missing; return false }
        engineState = .preparing(0)
        let t0 = CACurrentMediaTime()
        let result = await service.load { [weak self] f in Task { @MainActor in self?.preparingProgress(f) } }
        switch result {
        case .failure(let e): engineState = .failed("\(e)"); routeWaiting = false; return false
        case .success(let (loadMs, indexMs)):
            engineState = .ready(String(format: "graph %.0f ms · snap index %.0f ms", loadMs, indexMs))
            NSLog("ENGINE_PREPARE graph %.0f ms, prepare %.0f ms, total %.0f ms", loadMs, indexMs, (CACurrentMediaTime() - t0) * 1000)
            if cellEngine == nil { matcher = await service.matcher() }
            matcher?.vehicle = vehicle.request  // #162: truck-only turn bans apply while matching
            if routeWaiting { routeWaiting = false; Task { await compute() } }  // asked for while preparing (#182)
            return true
        }
    }

    /// Progress of the snap index build. Reports can arrive after the engine is ready; those are ignored.
    fileprivate func preparingProgress(_ f: Double) {
        if isPreparing { engineState = .preparing(f) }
    }

    /// A region is about to be replaced or deleted (#133): clear the route and navigation (a route on the old graph is
    /// meaningless), then drop every reference to the engine so its mapped graph file is released. `service.close`
    /// runs on the engine's queue after any route request still waiting there.
    func closeEngine() async {
        reset()
        tracker = nil; matcher = nil; ahead = nil; cellEngine = nil; CellDirections.shared.release(); laneMotion.stop(); laneFeed = nil; laneEstimate = nil
        DrivingHistoryStore.shared.endTrip()  // the recorder follows edge ids of the graph being closed
        engineState = .loading; routeWaiting = false
        await service.close()
    }

    /// The new region's files are in place: load them (or show the "missing" state when the region has no graph).
    func reopenEngine() async { _ = await openEngine() }

    func load() async {
        if !(await openEngine()), !CellDirections.enabled { return }  // without a region graph, directions come from graph cells
        // Debug launch arguments: `-route lat,lon,lat,lon` (repeatable screenshots),
        // `-fly <s>` / `-routeloop <s>` (fps test: camera fly-over, without / with routes running).
        let args = UserDefaults.standard
        if let p = args.string(forKey: "route")?.split(separator: ",").compactMap({ Double($0) }), p.count == 4 {
            start = .init(latitude: p[0], longitude: p[1]); destination = .init(latitude: p[2], longitude: p[3])
            nextPressIsStart = true; overlayVersion += 1
        }
        if let p = args.string(forKey: "stops")?.split(separator: ",").compactMap({ Double($0) }), p.count >= 2 {  // `-stops lat,lon,lat,lon`
            stops = stride(from: 0, to: p.count - 1, by: 2).map { Stop(coord: .init(latitude: p[$0], longitude: p[$0 + 1]), name: "Stop \($0 / 2 + 1)") }
        }
        if destination != nil { await compute() }
        if args.integer(forKey: "alt") > 0 {
            for _ in 0..<100 where routes.count <= args.integer(forKey: "alt") { try? await Task.sleep(for: .milliseconds(100)) }  // #145: alternatives arrive after the route
            choose(args.integer(forKey: "alt"))
        }  // `-alt i`: select alternative i (screenshots)
        if args.bool(forKey: "navigate") { startNavigation() }
        if args.double(forKey: "freedriveStop") > 0 { freeTrigger.stopAfter_s = args.double(forKey: "freedriveStop") }  // LB-046: `-freedriveStop 20` ends it after 20 s stopped (demos)
        if args.bool(forKey: "freedrive") { toggleFreeDrive() }  // LB-046: `-freedrive YES` starts it as the button does
        if args.double(forKey: "fly") > 0 { await flyTest(seconds: args.double(forKey: "fly"), routing: false) }
        if args.double(forKey: "routeloop") > 0 { await flyTest(seconds: args.double(forKey: "routeloop"), routing: true) }
    }

    /// First long-press sets the start, the second the destination; the next one starts over.
    func longPress(_ c: CLLocationCoordinate2D) {
        if addingStop && destination != nil { return addStop(c, name: nil) }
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
        if start == nil && !navigating { overlayVersion += 1 }
    }

    /// Every fix: while navigating, match it to a road and snap it to the route (LB-049), publish progress, and reroute
    /// after two fixes in a row on another road (or, with no road matched, more than 40 m off the line).
    func fix(_ loc: CLLocation) {
        let t0 = CACurrentMediaTime()
        setHere(loc.coordinate)
        guard navigating else { freeDriveFix(loc); return }
        guard let m = tracker?.update(GPSFix(loc)) else { return }
        if cellEngine == nil { DrivingHistoryStore.shared.observe(edge: m.road?.edge, graph: matcher?.graph) }  // the history is keyed to the region graph  // LB-048: the turn actually taken
        let p = m.progress
        if p.step != progress?.step { overlayVersion += 1 }  // move the upcoming-turn highlight
        progress = p
        arrival = estimate(p)
        feedLanes(loc, p)
        refreshLaneStage()
        onProgress?(p)
        TripResume.shared.note(self, loc: loc, cells: cellEngine != nil, stopsReached: stopsReached)  // NAV-14: saved for a kill or crash
        announceRoadWarning(speed_mps: loc.speed)  // LB-041: spoken road warnings, never over a turn prompt
        if let g = matcher?.graph {  // LB-047: runs per fix on the road guidance already matched; changes nothing visible
            ahead = ahead ?? AheadGuidance(graph: g)
            ahead?.update(route: route, routeID: routeID, vehicle: vehicle.request, fix: GPSFix(loc), road: m.road,
                           history: DrivingHistoryStore.shared.history)  // #171: the learned turns, empty after Clear
            publishBadge(loc, graph: g)
        }
        let confirmed = offRoute.record(offset_m: m.offRouteOffset_m, at: GeoPoint(loc.coordinate), speed_mps: loc.speed,
                                        accuracy_m: loc.horizontalAccuracy)  // LB-049: on another road, or far off the line; LB-081: only while moving
        if confirmed { voice.offRoute() }  // LB-036: silence the old route for good, the reroute starts fresh
        if m.offRouteOffset_m <= offRoute.threshold_m { speak(p) }  // no new prompt on a fix that may be the first off-route one
        if confirmed && !rerouting && CACurrentMediaTime() >= rerouteRetryAt { Task { await reroute(from: loc, road: m.road, since: t0) } }
    }

    // MARK: lane estimate (LB-091)

    /// Every fix: the lane estimator takes the fix's lateral offset, the anchors and lane-count changes the route gives, and the
    /// lane changes the motion source reports; motion is started and stopped where the route wants it.
    private func feedLanes(_ loc: CLLocation, _ p: GuidanceProgress) {
        guard laneFeedOn, laneFeed != nil else { return }
        let t0 = CACurrentMediaTime()
        laneFeed?.fix(raw: GeoPoint(loc.coordinate), accuracy_m: loc.horizontalAccuracy, t: loc.timestamp.timeIntervalSinceReferenceDate, progress: p)
        publishLane()
        laneMotion.setSpeed(loc.speed)
        syncLaneMotion()
        let ms = (CACurrentMediaTime() - t0) * 1000
        laneCost.n += 1; laneCost.sum += ms; laneCost.max = max(laneCost.max, ms)
        if laneCost.n == 30 {  // every 30 fixes: the main-thread cost of the whole lane feed, `LANE_FEED_COST`
            NSLog("LANE_FEED_COST 30 fixes avg %.3f ms max %.3f ms (estimator %.3f ms avg)", laneCost.sum / 30, laneCost.max,
                  (laneFeed.map { $0.cost.seconds / Double(max($0.cost.fixes, 1)) } ?? 0) * 1000)
            laneCost = (0, 0, 0)
        }
    }

    /// A lane change from the phone's motion (real, `LaneMotion`, or the simulator's synthetic one, `SimDrive`).
    func laneChanged(_ e: LaneChangeDetector.Event) {
        guard navigating, laneFeedOn else { return }
        laneFeed?.laneChange(e)
        publishLane()
        refreshLaneStage()
    }

    private func publishLane() {
        let e = laneFeed?.estimate
        if e?.lane != laneEstimate?.lane || Int(((e?.confidence ?? -1) * 100).rounded()) != Int(((laneEstimate?.confidence ?? -1) * 100).rounded()) {
            laneEstimate = e
            if SimDrive.shared.active, let e, let p = progress {  // `LANE_ESTIMATE`: the simulated drive's lane estimate over the route, for the stats in results/m8/LB-091.md
                NSLog("LANE_ESTIMATE to_end %.0f m lane %@ confidence %.2f", p.remaining_m, e.lane.map(String.init) ?? "unknown", e.confidence)
            }
        }
    }

    /// The stage under the 80% rule: the debug override if given, else the estimate's confidence (nil: unknown, no lanes).
    private func refreshLaneStage() {
        guard let p = progress else { return }
        let stage = lanePlanner?.state(remaining_m: p.remaining_m, confidence: laneConfidence ?? laneEstimate?.confidence)
        if stage != laneStage { laneStage = stage }
    }

    /// Motion only while guiding through a lane stretch, and never with a simulated drive (its source is synthetic) or the record
    /// mode on (it samples the sensors itself and reports its lane changes here).
    func syncLaneMotion() {
        let want = navigating && laneFeedOn && !SimDrive.shared.active && !MotionRecorder.shared.recording
            && progress.map { laneFeed?.wantsMotion(remaining_m: $0.remaining_m) ?? false } == true
        if want {
            if laneMotion.onChange == nil { laneMotion.onChange = { [weak self] e in self?.laneChanged(e) } }
            laneMotion.start()
        } else { laneMotion.stop() }
    }

    /// Whether the simulated drive should make motion now (the same rule, for `SimDrive`).
    var laneWantsMotion: Bool { navigating && laneFeedOn && progress.map { laneFeed?.wantsMotion(remaining_m: $0.remaining_m) ?? false } == true }
    /// Whether lane changes can be seen on this drive: a real gyroscope, or the simulated drive's synthetic one. Without it the
    /// feed stays unsure (it does not claim a lane from the GPS offset alone).
    func setLaneMotionSeen(_ on: Bool) { rebuildLaneFeed(hasMotion: on) }

    private func rebuildLaneFeed(hasMotion: Bool) {
        laneFeed = route.map { LaneFeed(route: $0, hasMotion: hasMotion) }
        laneEstimate = nil
    }

    private func publishBadge(_ loc: CLLocation, graph g: Graph) {
        let l = ahead?.state.speedLimit, country = g.metadata["country"] as? String ?? "US"
        let b = SpeedBadge.make(value: l?.value, unit: l?.unit, conditional: l?.conditional ?? false, country: country,
                                speed_mps: loc.speed, margin: SpeedBadge.margin, inferred: l?.inferred ?? false)
        if b != speedBadge { speedBadge = b }  // published on change only: no redraw for a fix that shows the same
    }

    // MARK: free drive (LB-046)

    /// Free drive is "no route driven": it starts by itself when the car holds speed (`FreeDriveTrigger`), or by the button, and
    /// gives way to a route the moment one starts. Foreground only, like every fix the app gets.
    /// Not navigating: decide whether free drive is on, and while it is, match the fix to a road (no route to follow),
    /// run the horizon on it with no route, and show the limit, the nearest warning or curve and say it once.
    private func freeDriveFix(_ loc: CLLocation) {
        let t0 = CACurrentMediaTime()
        defer { if freeDrive { logFreeCost((CACurrentMediaTime() - t0) * 1000) } }
        let now = Date.now.timeIntervalSinceReferenceDate, speed = loc.speed >= 0 ? loc.speed : derivedSpeed(loc, now: now)
        if FreeDriveSettings.auto || freeDrive { freeTrigger.update(speed_mps: speed, now: now, routeActive: false) }
        if freeTrigger.active != freeDrive { freeTrigger.active ? beginFreeDrive() : endFreeDrive(routeStarted: false) }
        guard freeDrive, let matcher else { return }
        let g = matcher.graph, gps = GPSFix(loc)
        let road = matcher.update(gps)
        let a = ahead ?? AheadGuidance(graph: g)
        ahead = a
        a.update(route: nil, routeID: Self.freeRouteID, vehicle: vehicle.request, fix: gps, road: road, history: DrivingHistoryStore.shared.history)
        publishBadge(loc, graph: g)
        let country = g.metadata["country"] as? String ?? "US", v = speed ?? -1
        let sel = FreeDriveAlerts.selection(a.state, speed_mps: v, vehicle: vehicle.request,
                                            cameras: SpeedCameraAlerts.enabled(country: country, setting: RoadWarningSettings.cameraSetting))
        let alert = sel.chip.map { FreeDriveAlert(warning: $0, distance_m: ($0.at_m / 5).rounded() * 5) }
        let all = FreeDriveAlerts.warnings(a.state, speed_mps: v >= 0 ? v : a.state.speedLimit?.limit_mps ?? 0, vehicle: vehicle.request,
                                           cameras: SpeedCameraAlerts.enabled(country: country, setting: RoadWarningSettings.cameraSetting))
        let signs = MapSigns.visible(all, traveled_m: 0, laneStage: false)  // LB-099
        if signs.map(\.id) != freeSigns.map(\.id) { freeSigns = signs }
        freeSignal = MapSigns.nextSignal(all, traveled_m: 0, laneStage: false, chip: sel.chip).map { ($0.warning, ($0.distance_m / 5).rounded() * 5) }
        if alert != freeAlert { freeAlert = alert }  // the distance moves in steps of 5 m: a fix that shows the same draws nothing
        voice.announceFree(sel, speed_mps: v >= 0 ? v : a.state.speedLimit?.limit_mps ?? 0, enabled: RoadWarningSettings.spoken, metric: !RoadWarningSettings.imperial(country))
    }

    /// Main-thread cost of one free-drive fix (match, horizon, chip, voice), logged every 30 fixes: `FREE_DRIVE_COST`.
    private func logFreeCost(_ ms: Double) {
        freeCost.n += 1; freeCost.sum += ms; freeCost.max = max(freeCost.max, ms)
        if freeCost.n == 30 {
            NSLog("FREE_DRIVE_COST 30 fixes avg %.2f ms max %.2f ms", freeCost.sum / 30, freeCost.max)
            freeCost = (0, 0, 0)
        }
    }

    /// GPS speed from two fixes, for a fix CoreLocation gave none (-1).
    private func derivedSpeed(_ loc: CLLocation, now: Double) -> Double? {
        defer { lastFix = (loc.coordinate, now) }
        guard let l = lastFix, now - l.t > 0.2, now - l.t < 10 else { return nil }
        return MapMatcher.meters(l.c.latitude, l.c.longitude, loc.coordinate.latitude, loc.coordinate.longitude) / (now - l.t)
    }

    /// The button: start free drive now, or end it (a car moving on does not start it again until it has stopped once).
    func toggleFreeDrive() {
        guard !navigating else { return }
        if freeDrive { freeTrigger.end(); endFreeDrive(routeStarted: false) }
        else { freeTrigger.start(now: Date.now.timeIntervalSinceReferenceDate); beginFreeDrive() }
    }

    private func beginFreeDrive() {
        freeDrive = true; NavBackground.shared.sync(navigating: false, freeDrive: true)
        NSLog("FREE_DRIVE on%@", freeTrigger.manual ? " (button)" : "")
        freeTimer?.cancel()
        freeTimer = Task { [weak self] in  // the clock ends it when the car stops and no more fixes come
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                if !freeTrigger.tick(now: Date.now.timeIntervalSinceReferenceDate) { endFreeDrive(routeStarted: false); return }
            }
        }
    }

    /// Ends free drive and clears what it showed. A route starting keeps what was said (the places ahead are not said again);
    /// stopping, or the driver ending it, starts the next drive with nothing said.
    private func endFreeDrive(routeStarted: Bool) {
        guard freeDrive else { return }
        freeTimer?.cancel(); freeTimer = nil
        freeDrive = false; NavBackground.shared.sync(navigating: navigating, freeDrive: false); freeAlert = nil; freeSigns = []; freeSignal = nil; speedBadge = nil
        if !routeStarted { voice.endFree() }
        NSLog("FREE_DRIVE off (%@)", routeStarted ? "route started" : "stopped")
    }

    private func estimate(_ p: GuidanceProgress) -> Date {
        let now = Date.now.timeIntervalSinceReferenceDate
        estimator.update(remaining_s: p.arrived ? 0 : p.remaining_s, at: now)
        return Date(timeIntervalSinceReferenceDate: estimator.arrival ?? now)
    }

    /// Hands the upcoming maneuver to the voice. Leg speed: the previous maneuver's distance over its duration.
    private func speak(_ p: GuidanceProgress) {
        guard let ms = route?.maneuvers, p.step > 0, p.step < ms.count, !p.arrived else { return }
        let m = ms[p.step], prev = ms[p.step - 1]
        let legSpeed = prev.duration_s > 0 ? prev.distance_m / prev.duration_s : 0
        voice.reassure(route: routeID, step: p.step, road: VoicePrompt.legRoad(prev), toStep_m: p.toStep_m, legLength_m: prev.distance_m)
        voice.update(route: routeID, step: p.step, type: m.type, instruction: VoicePrompt.chained(m, next: p.step + 1 < ms.count ? ms[p.step + 1] : nil, legSpeed: legSpeed),
                     legSpeed: legSpeed, toStep_m: p.toStep_m, at: p.snappedPoint)
    }

    /// Follows the current position from here on; a start pin is dropped, so reroutes start where the car is.
    func startNavigation() {
        guard let r = route else { return }
        altsCancel?.cancel(); altsCancel = nil  // #155: no alternatives are wanted from here on, and a reroute may follow soon
        start = nil; navigating = true; routes = []; offRoute.reset(); estimator.reset(); overlayVersion += 1
        freeTrigger.update(speed_mps: nil, now: Date.now.timeIntervalSinceReferenceDate, routeActive: true); endFreeDrive(routeStarted: true)  // LB-046
        tracker = MatchedRouteTracker(route: r, line: line, matcher: matcher)
        laneFeed?.reset(); laneEstimate = nil
        if cellEngine != nil { CorridorPrefetcher.shared.start(along: line) }  // NAV-5 / WW-9
        NavBackground.shared.sync(navigating: true, freeDrive: false)  // NAV-9: fixes, indicator and voice continue when locked
        TripResume.shared.note(self, loc: nil, cells: cellEngine != nil, stopsReached: stopsReached)  // NAV-14
    }

    func stopNavigation() {
        CorridorPrefetcher.shared.stop()
        TripResume.shared.clear()  // NAV-14: ended on purpose, nothing to resume
        DrivingHistoryStore.shared.endTrip()
        navigating = false; stopsReached = 0; tracker = nil; progress = nil; arrival = nil; speedBadge = nil; laneStage = nil; voice.stop(); overlayVersion += 1
        laneMotion.stop(); laneFeed?.reset(); laneEstimate = nil
        NavBackground.shared.sync(navigating: false, freeDrive: freeDrive)
        if !line.isEmpty { camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: line) }
    }

    /// Routes again from the fix that went off the route: from the matched road and its direction when there is one
    /// (LB-049; the raw fix may be nearer the road just left), else from the raw fix and its course. `since`: when that
    /// fix arrived; the logged time runs from then until the new route and its first progress are published.
    private func reroute(from loc: CLLocation, road: RoadMatch?, since t0: Double) async {
        guard let d = destination else { return }
        rerouting = true
        let bg = NavBackground.shared.beginTask("reroute"); NavBackground.shared.noteReroute()  // NAV-9: finish even if the app leaves the front now
        defer { rerouting = false; NavBackground.shared.endTask(bg) }
        altsCancel?.cancel(); altsCancel = nil  // #155: a background alternatives search must not hold the engine queue

        // Stops already reached are dropped; the reroute goes through the rest (LB-051).
        let passed = StopNumbering.passed(route: route, step: progress?.step ?? 0)
        let from: CLLocationCoordinate2D = road.map { .init(latitude: $0.lat, longitude: $0.lon) } ?? loc.coordinate
        let heading = road?.bearing_deg ?? (loc.course >= 0 && loc.speed > 1 ? loc.course : nil)  // LB-034: no U-turn after a missed turn
        let via = remainingStops(passed: passed)  // original stop numbers (#121)
        var resp: RouteResponse?, joined: Engine?
        if cellEngine == nil {
            (resp, _) = await service.route(from, d, vehicle: vehicle.request, options: avoid.request, heading: heading, via: via, traffic: currentTraffic)
            // off the region's roads (over the state line): the graph cells answer
            if CellDirections.enabled, let code = resp?.error?.code, Self.beyondRegion.contains(code) { resp = nil } else if resp == nil { return }
        }
        if resp == nil {
            let cancel = RouteService.Cancel()
            cellCancel?.cancel(); cellCancel = cancel
            let mine = seq
            let out = await CellDirections.shared.route(service.request(from, d, vehicle: vehicle.request, options: avoid.request, heading: heading, via: via), reroute: cellEngine != nil, cancel: cancel)
            guard navigating, mine == seq else { return }
            switch out {
            case .cancelled: return
            case .offline:
                error = OfflineText.rerouteNeedsRoads
                rerouteRetryAt = CACurrentMediaTime() + 10  // not on every fix
                return
            case .refused(let code, let message):
                error = CellDirections.message(code: code, message, from: (from.latitude, from.longitude), to: (d.latitude, d.longitude))
                rerouteRetryAt = CACurrentMediaTime() + 10
                return
            case .answer(let answer, let e):
                resp = answer; joined = e
            }
        }
        guard navigating, let resp, let r = resp.route else { return }
        if let joined, joined !== cellEngine {
            await adopt(joined)
            guard navigating else { return }
        }
        error = nil; rerouteRetryAt = 0
        seq += 1  // a route still being computed for the old origin must not replace this one
        StopNumbering.commit(passed: passed, stops: &stops, reached: &stopsReached)
        setRoute(r)
        if cellEngine != nil { CorridorPrefetcher.shared.start(along: line) }
        estimator.reset()  // new route: its own estimate, no smoothing from the old one
        progress = tracker?.update(GPSFix(loc))?.progress
        if let p = progress { arrival = estimate(p); speak(p) }
        offRoute.reset(anchor: GeoPoint(loc.coordinate))  // LB-081: drift from here is judged by movement
        timing = String(format: "reroute %.0f ms (engine %.0f ms)", (CACurrentMediaTime() - t0) * 1000, resp.meta.compute_ms)
        print("REROUTE", timing!, "from", loc.coordinate.latitude, loc.coordinate.longitude)
    }

    /// Error codes that say the region graph does not have the roads for a request, rather than that no route exists.
    private static let beyondRegion: Set<String> = ["out_of_region", "no_road_nearby", "no_route"]

    /// Switches guidance to the graph the next route's edge ids belong to: `nil` for the region graph, else a join of graph cells.
    private func adopt(_ joined: Engine?) async {
        cellEngine = joined
        ahead = nil
        if let e = joined { matcher = await Task.detached(priority: .userInitiated) { e.makeMatcher() }.value }
        else { matcher = await service.matcher() }
        matcher?.vehicle = vehicle.request
    }

    /// The stops still to drive after `passed` more were reached, each with its trip number (#121, #161): every request made while navigating uses this.
    private func remainingStops(passed: Int) -> [Coordinate] {
        let rest = stops.dropFirst(passed)
        return zip(rest, StopNumbering.numbers(reached: stopsReached + passed, count: rest.count)).map { $0.waypoint(number: $1) }
    }

    private func setRoute(_ r: Route) {
        route = r
        estimator.traffic = TrafficDelay(route: r, requestedAt: Date().timeIntervalSince1970)?.hook()  // LB-053 hook: the live delay still ahead
        line = r.geometry.coordinates.map { .init(latitude: $0[1], longitude: $0[0]) }
        routeID += 1; overlayVersion += 1
        lanePlanner = LaneStagePlanner(route: r); laneStage = nil
        rebuildLaneFeed(hasMotion: SimDrive.shared.active ? SimDrive.shared.laneMotion : laneMotion.available)  // LB-091: a new route is a new estimate
        if navigating { tracker = MatchedRouteTracker(route: r, line: line, matcher: matcher) }
    }

    func addStop(_ c: CLLocationCoordinate2D, name: String?) {
        stops.append(Stop(coord: c, name: name ?? "Dropped pin")); stopsChanged()
        if let name { PlacesStore.shared.addRecent(Place(name: name, coord: c)) }  // #123: a named stop is a recent too
    }

    /// LB-065 (Go on the voice plan card): the planned stops in the plan's order and the destination become the trip, routed once
    /// from the current position. `startNow` also starts guidance when the route is ready.
    func setTrip(destination d: CLLocationCoordinate2D, name: String, stops planned: [Stop], startNow: Bool) async {
        if navigating { stopNavigation() }
        start = nil; stops = planned; stopsReached = 0; addingStop = false
        destination = d; destinationName = name; nextPressIsStart = true; overlayVersion += 1
        await compute()
        if startNow, route != nil, error == nil, !navigating { startNavigation() }
    }

    /// NAV-14 (US-28): puts a saved trip back and starts guidance. `restoreRoute`: the saved route as it was (same edge ids, so the
    /// region graph must be the one it was planned on), else the trip is calculated again from the current position.
    func resumeTrip(_ t: SavedTrip, restoreRoute: Bool) async {
        if navigating { return }
        start = nil; addingStop = false; nextPressIsStart = true
        stops = t.stops.map { Stop(coord: .init(latitude: $0.lat, longitude: $0.lon), name: $0.name) }; stopsReached = t.stopsReached
        destination = .init(latitude: t.destLat, longitude: t.destLon); destinationName = t.destinationName
        if restoreRoute && cellEngine == nil {
            seq += 1; routes = [t.route]; selected = 0; error = nil; busy = false
            setRoute(t.route)
        } else { await compute() }
        if route != nil, error == nil, !navigating { startNavigation(); tracker?.seekOnFirstFix = true }  // the car is somewhere along the saved route
    }

    func moveStops(from: IndexSet, to: Int) { stops.move(fromOffsets: from, toOffset: to); stopsChanged() }
    func removeStops(at: IndexSet) { stops.remove(atOffsets: at); stopsChanged() }

    private func stopsChanged() {
        addingStop = false; overlayVersion += 1
        if destination != nil { Task { await compute() } }
    }

    func setDestination(_ c: CLLocationCoordinate2D, name: String?, credit: String? = nil) {
        if addingStop && destination != nil { return addStop(c, name: name) }
        destination = c; destinationName = name; destinationCredit = credit; nextPressIsStart = true; overlayVersion += 1
        Task { await compute() }
    }

    func reset() {
        start = nil; destination = nil; destinationName = nil; stops = []; stopsReached = 0; addingStop = false; nextPressIsStart = true; overlayVersion += 1; clearRoute()
    }

    func focus(_ m: Maneuver) {
        camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: [.init(latitude: m.location.lat, longitude: m.location.lon)])
    }

    /// Alternatives other than the selected route, for the map.
    var altLines: [(index: Int, line: [CLLocationCoordinate2D])] {
        routes.indices.filter { $0 != selected }.map { i in (i, routes[i].geometry.coordinates.map { .init(latitude: $0[1], longitude: $0[0]) }) }
    }

    /// Tap on an alternative (sheet or map): it becomes the route.
    func choose(_ i: Int) {
        guard !navigating, routes.indices.contains(i), i != selected else { return }
        selected = i
        setRoute(routes[i])
    }

    private func clearRoute() {
        seq += 1; altsCancel?.cancel(); cellCancel?.cancel(); busyNote = nil; overlayVersion += 1; route = nil; line = []; routes = []; error = nil; timing = nil; busy = false; traffic = nil
        if navigating { stopNavigation() }
        if cellEngine != nil {  // back to the region graph for free drive, search and the voice planner; the joined roads are let go
            cellEngine = nil; matcher = nil; ahead = nil; CellDirections.shared.release()
            let mine = seq
            Task {
                let m = await service.matcher()
                guard mine == seq, cellEngine == nil else { return }  // a newer route has set its own
                matcher = m; matcher?.vehicle = vehicle.request
                NSLog("CELL_CLEARED matcher on %@", m == nil ? "nothing" : "the region graph")
            }
        }
    }

    /// NAV-5: whether the route on screen came from graph cells (else the installed region's graph answered).
    var usesCells: Bool { cellEngine != nil }

    /// NAV-5: the request for the route on screen, for "Save this trip" to route again with the cache recording.
    func savedTripRequest() -> RouteRequest? {
        guard let o = origin, let d = destination else { return nil }
        return service.request(o, d, vehicle: vehicle.request, options: avoid.request, heading: nil, via: remainingStops(passed: 0))
    }

    func compute() async {
        guard let o = origin, let d = destination else {
            error = "No start yet: long-press the map to set one, or set a simulated location."
            return
        }
        // WW-19: the road data and search cover the manifest's coverage only; say so instead of failing with a vague error.
        if ([o, d] + stops.map(\.coord)).contains(where: { !WorldCoverage.shared.contains($0) }) {
            seq += 1; busy = false; route = nil; line = []; routes = []; overlayVersion += 1
            error = OutsideCoverage.route
            return
        }
        let points = [o, d] + stops.map(\.coord)
        let regionReady: Bool
        if case .ready = engineState { regionReady = await service.covers(points) } else {
            // the engine is still preparing (or a region reloads): route as soon as it is ready (#182). With no region graph at all, the
            // graph cells answer.
            if isPreparing { routeWaiting = true; error = nil; return }
            guard CellDirections.enabled else { return }
            regionReady = false
        }
        if !vehicle.missing.isEmpty {
            seq += 1; route = nil; line = []; routes = []; overlayVersion += 1
            error = "Vehicle profile needs its \(vehicle.missing.joined(separator: " and ")) before routing."
            return
        }
        seq += 1
        let mine = seq
        let passed = navigating ? StopNumbering.passed(route: route, step: progress?.step ?? 0) : 0  // before the await: the route and step it reads are the ones the request was made for
        altsCancel?.cancel(); altsCancel = nil  // #145: alternatives for the old request are no longer wanted
        cellCancel?.cancel(); cellCancel = nil; busyNote = nil
        busy = true; error = nil
        // #145: the best route first, without alternatives; they follow in the background.
        // #161: while navigating, stops already reached are not routed again and the rest keep their original numbers.
        let via = remainingStops(passed: passed)
        var regional: RouteResponse?, wallMs = 0.0
        if regionReady || (!CellDirections.enabled) {
            let r = await service.route(o, d, vehicle: vehicle.request, options: avoid.request, via: via, traffic: navigating && cellEngine == nil ? currentTraffic : nil)
            guard mine == seq, let got = r.0 else { return }  // a newer request replaced this one
            (regional, wallMs) = (got, r.1)
        }
        var joined: Engine?
        // The region graph's answer stands, "no legal route for this vehicle" included. Graph cells are asked when it has no roads for the trip.
        if CellDirections.enabled, regional == nil || regional?.error.map({ Self.beyondRegion.contains($0.code) }) == true {
            let cancel = RouteService.Cancel()
            cellCancel = cancel
            busyNote = "Getting the roads for this trip…"
            let t0 = CACurrentMediaTime()
            let out = await CellDirections.shared.route(service.request(o, d, vehicle: vehicle.request, options: avoid.request, heading: nil, via: via), cancel: cancel)
            guard mine == seq else { return }
            busyNote = nil; wallMs = (CACurrentMediaTime() - t0) * 1000
            switch out {
            case .cancelled: busy = false; return
            case .offline:
                if regional == nil {
                    busy = false; route = nil; line = []; routes = []; overlayVersion += 1
                    error = CellDirections.offlineMessage
                    return
                }  // inside the region's box with no connection: the region graph's own message below
            case .refused(let code, let message):
                if regional == nil || code == "trip_too_long" {
                    busy = false; route = nil; line = []; routes = []; overlayVersion += 1
                    error = CellDirections.message(code: code, message, from: (o.latitude, o.longitude), to: (d.latitude, d.longitude))
                    return
                }
            case .answer(let answer, let e):
                regional = answer; joined = e
            }
        }
        guard let resp = regional else { return }
        if resp.route != nil, joined !== cellEngine {
            await adopt(joined)
            guard mine == seq else { return }
        }
        busy = false
        timing = String(format: "route %.0f ms (engine %.0f ms)", wallMs, resp.meta.compute_ms)
        print("ROUTE_FIRST", timing!)
        if let r = resp.route {
            routes = [r]; selected = 0
            StopNumbering.commit(passed: passed, stops: &stops, reached: &stopsReached)  // reached stops are not routed again
            setRoute(r)
            if let n = destinationName { PlacesStore.shared.addRecent(Place(name: n, coord: d)) }  // LB-054: recents
            if !navigating { camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: line) }
            if !navigating { traffic = nil }
            if !navigating && cellEngine == nil {  // live traffic and alternatives are matched against the region graph
                Task {
                    await applyLiveTraffic(mine, r, o, d)  // LB-199: then the same request again with live speeds, when there is a key
                    if stops.isEmpty { await addAlternatives(mine, o, d) }  // LB-050: none with stops
                }
            }
        } else {
            route = nil; line = []; routes = []
            error = Self.message(resp.error)
        }
        overlayVersion += 1
    }

    /// Asks for alternatives in the background (#145) and adds them after the route already shown. The shown route and the
    /// selection stay as they are; a result for a request that has since changed (`seq`) or started navigating is dropped.
    private func addAlternatives(_ mine: Int, _ o: CLLocationCoordinate2D, _ d: CLLocationCoordinate2D) async {
        let cancel = RouteService.Cancel()
        altsCancel = cancel
        let (resp, ms) = await service.route(o, d, vehicle: vehicle.request, options: avoid.request, alternatives: 3, traffic: currentTraffic, cancel: cancel)
        guard mine == seq, !cancel.isCancelled, !navigating, let alts = resp?.routes, alts.count > 1, selected == 0, routes.count == 1 else { return }
        routes += alts.dropFirst()  // alts[0] is the route already shown
        timing = (timing ?? "") + String(format: " · alternatives +%.0f ms", ms)
        print("ROUTE_ALTS", String(format: "%.0f ms, %d alternatives", ms, alts.count - 1))
        overlayVersion += 1  // the map draws the grey lines
    }

    /// The overlay to send now: the trip's, with its age brought up to date (the engine drops it past 30 min).
    private var currentTraffic: TrafficOverlay? {
        guard var t = traffic?.overlay, let at = traffic?.observed else { return nil }
        t.age_s = max(0, (Date().timeIntervalSince1970 - at).rounded())
        return t
    }

    /// LB-199: fetches flow tiles for the first 40 min of the route just shown (typical speeds), matches them on the device and
    /// asks for the route again with them. Without a key, with live traffic off or no network, nothing changes. The route
    /// shown is replaced only if the request is still current.
    private func applyLiveTraffic(_ mine: Int, _ typical: Route, _ o: CLLocationCoordinate2D, _ d: CLLocationCoordinate2D) async {
        guard let key = TrafficFeed.activeKey, let engine = service.engine else { return }
        let t0 = CACurrentMediaTime()
        guard let got = await TrafficFeed.shared.overlay(for: typical, engine: engine, key: key), mine == seq, !navigating else { return }
        traffic = (got.overlay, Date().timeIntervalSince1970 - got.overlay.age_s)
        let (resp, _) = await service.route(o, d, vehicle: vehicle.request, options: avoid.request, via: remainingStops(passed: 0), traffic: currentTraffic)
        guard mine == seq, !navigating, let r = resp?.route else { return }
        routes = [r]; selected = 0
        setRoute(r)
        timing = (timing ?? "") + String(format: " · traffic +%.0f ms (%d tiles)", (CACurrentMediaTime() - t0) * 1000, got.tiles)
        overlayVersion += 1
    }

    static func message(_ e: RouteError?) -> String {
        switch e?.code {
        case "out_of_region": return "Outside the roads on this iPhone. Connect to the internet to plan this trip."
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
            let (r, ms) = await service.route(o, d, vehicle: vehicle.request, options: avoid.request)
            n += 1; total += ms; ok += r?.route != nil ? 1 : 0
        }
        print(String(format: "flytest routing=%@: %d routes (%d ok) in %.1f s, mean %.1f ms", "\(routing)", n, ok, seconds, total / Double(max(n, 1))))
    }
}
