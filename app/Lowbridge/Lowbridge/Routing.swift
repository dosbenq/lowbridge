import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeRegions
import LowbridgeTripPlanner
import Observation
import QuartzCore
import UIKit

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
    private(set) var heading: Double?  // the course of the last fix, when it had one (the marker points along it)
    private(set) var here: CLLocationCoordinate2D?  // current (simulated) location: the default start
    var start: CLLocationCoordinate2D?            // set by "Directions from here" on the place card
    var destination: CLLocationCoordinate2D?
    /// The destination's name; any change also clears `destinationCredit`.
    var destinationName: String? { didSet { if destinationName != oldValue { destinationCredit = nil } } }
    /// LB-084: credit line of a destination from Overture Maps Places ("Place data: Overture Maps Foundation, Foursquare").
    var destinationCredit: String?
    var stopsReached = 0                  // stops dropped by reroutes: the spoken and shown numbers stay the trip's own (LB-105)
    var stops: [Stop] = []                        // in driving order
    var searching = false                         // the search field has focus: the route panel folds away so results show
    var addingStop = false                        // the next search result or long-press adds a stop
    var movingCar = false                         // the next long-press says where the car is
    var stopActions = StopActions()               // Remove and Retry on the drive bar (RouteModel+Trip.swift)
    @ObservationIgnored var stopsAdding: [Stop] = []      // added mid-drive, the route has not answered yet
    @ObservationIgnored var stopsFailed: [UUID: Stop] = [:]
    var route: Route?
    var line: [CLLocationCoordinate2D] = []
    var routes: [Route] = []         // best route first, then alternatives (LB-050); empty while navigating
    var selected = 0                 // index of `route` in `routes`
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
    /// ND-6: what a trip is planned with: the avoid options and, for the Beginner level, `calm` (the calmer route first, the fastest after it, with
    /// `route.tradeoff` for the card); for the other levels, the roads the driver usually takes (`route.usual` when that way is not the
    /// fastest). Not while driving: a reroute is the ordinary search, so it stays quick.
    var planOptions: RouteOptions? {
        guard !navigating else { return avoid.request }
        var o = avoid.request ?? RouteOptions()
        if voice.settings.level == .beginner { o.calm = true; return o }
        guard let ways = DrivingHistoryStore.shared.usualWays else { return avoid.request }
        o.usual = ways
        return o
    }
    /// ND-6: how the shown route compares with the fastest, when the Beginner level asked for the calm one; nil otherwise. The route card (redesign) reads it.
    var calmTradeoff: CalmTradeoff? { routes.first?.tradeoff }
    var timing: String?                           // debug label
    /// NAV-22 (US-31): leave now, depart at or arrive by (RouteModel+Timing.swift); a change re-routes.
    var tripTime = TripTiming.fromLaunchArguments() { didSet { if tripTime != oldValue { timingChanged(); if destination != nil && !navigating { Task { await compute() } } } } }
    var timingNote: String?                       // "Leave by 7:12 AM to arrive by 8:00 AM"
    var panelHeight: CGFloat = 0                  // measured, so the map fits the routes above the panel
    var previewFits: Bool?                        // UI tests: every route is inside the part of the map the panel leaves free
    var camera: CameraCommand?
    var overlayVersion = 0           // bumped when line or pins change; the map redraws only then
    var nextPressIsStart = true
    var seq = 0
    @ObservationIgnored var altsCancel: RouteService.Cancel?  // the background alternatives request (#145)
    let service = RouteService()
    /// The engine over the joined graph cells the current route was planned on; nil while the route (if any) is the region graph's.
    /// Edge ids belong to one graph: the matcher, guidance and along-route search all follow this.
    @ObservationIgnored var cellEngine: Engine?
    var busyNote: String?
    /// The stops and destination of the route on screen (set with it): what a failed replan while driving goes back to.
    @ObservationIgnored private var planned: (stops: [Stop], destination: CLLocationCoordinate2D?, name: String?)?
    /// The first stretch of a long trip that a replan while driving set aside; put back if the replan fails.
    @ObservationIgnored private var replacedStretch: StretchInfo?
    /// The route on screen ends short of the destination: a long trip's first stretch, also while a replan of it is being tried.
    var routeIsPartial: Bool { stretch != nil || replacedStretch != nil }
    @ObservationIgnored private var asks = 0  // `compute` calls and clears, for the one wait that comes before `seq` moves
    /// NAV-1b: set while the route shown is only the first stretch of a long trip whose rest is being planned (RouteModel+FirstStretch.swift).
    var stretch: StretchInfo?
    @ObservationIgnored var pendingWhole: PendingWhole?
    @ObservationIgnored var restRetry = RestRetry()
    @ObservationIgnored var restTask: Task<Void, Never>?
    @ObservationIgnored var restLoaded = false
    @ObservationIgnored var switching = false
    @ObservationIgnored private(set) var slowZone: ClosedRange<Double>?  // where a Beginner slows down, metres along the route: amber on the map
    @ObservationIgnored var spotZone: ClosedRange<Double>?  // the run-up to a camera, police spot or lower limit: amber too
    @ObservationIgnored var driveSpeed = 0.0  // m/s, of the last fix
    @ObservationIgnored var laneCues: (route: Int, cues: LaneCues)?
    @ObservationIgnored var knownCache: (route: Int, clears: Int, turns: Set<Int>)?  // `knownTurns`, worked out once per route
    @ObservationIgnored var speechSpeed: Double?  // the same for the voice: nil when the fix has no speed
    @ObservationIgnored var stretchWanted: Int?  // the request (`seq`) a first stretch may still be shown for
    @ObservationIgnored var cellCancel: RouteService.Cancel?
    @ObservationIgnored var rerouteRetryAt = 0.0
    @ObservationIgnored private var carFix: CLLocation?  // the newest fix, navigating or not
    @ObservationIgnored var latestFix: CLLocation?  // the newest fix guidance has seen, for work that took a while
    // Live guidance (LB-027): `progress` changes on every fix while navigating.
    private(set) var navigating = false {
        didSet {
            DepartureOverride.shared.suspended = navigating  // NAV-22: a drive leaves now
            if !navigating { drivenTrail = [] }  // the drive is over: nothing of it stays grey
        }
    }
    var progress: GuidanceProgress? {
        didSet {
            if let p = progress { driven.note(routeID: routeID, along_m: p.along_m, offset_m: p.offset_m) }
            else { driven = DrivenRoute() }
        }
    }
    private var driven = DrivenRoute()  // what the map draws grey
    /// What was driven of the routes this drive has left behind (a reroute, a new stop): stays grey on the map.
    @ObservationIgnored private(set) var drivenTrail: [[CLLocationCoordinate2D]] = []
    /// Metres of the route line already driven; 0 when not guiding.
    var drivenDrawn_m: Double { navigating ? driven.drawn(routeID: routeID, points: line.count) : 0 }
    /// Which way the car faces at the start of a drive is not known until it has moved (app/Guidance `SetOff`).
    var setOff = SetOff()
    var setOffWords: SetOffWords?
    var rerouting = false
    /// The car left the route and there is no new one yet: the old turn is no longer what comes next.
    var lostRoute = false
    @ObservationIgnored var rerouteError: String?  // why the last reroute failed: dropped once the car is back on the route
    private(set) var routeID = 0                                 // bumped whenever `route` is replaced
    let voice = VoiceGuide()                                     // spoken prompts (LB-028)
    @ObservationIgnored var onProgress: ((GuidanceProgress) -> Void)?  // CarPlay: called once per fix
    @ObservationIgnored var tracker: MatchedRouteTracker?
    @ObservationIgnored var matcher: MapMatcher?  // LB-049; nil until the engine is loaded
    @ObservationIgnored var estimator = ArrivalEstimator()  // LB-053
    let arrivalSession = ArrivalSession()  // NAV-24 (US-27): side of street, summary, parking, park here
    @ObservationIgnored var ahead: AheadGuidance?  // LB-047: what's ahead, read from the horizon; no view reads it yet (#71, #72)
    var arrival: Date?  // smoothed arrival time, updated every fix
    var speedBadge: SpeedBadge?  // LB-040: the GPS speed and the limit in force; nil when neither is known, or not driving
    // Free drive (LB-046): the horizon without a route. `FreeDriveTrigger` (app/Guidance) says when it is on.
    var freeDrive = false                      // on: the limit, warnings and curve alerts of the most probable path
    var freeSigns: [RoadWarning] = []              // LB-099: signs and lights ahead, drawn on the map in free drive
    var freeSignal: (warning: RoadWarning, distance_m: Double)?  // LB-099: the next traffic light, for the pill
    var freeAlert: FreeDriveAlert?             // the chip: the nearest warning or curve ahead
    @ObservationIgnored var freeTrigger = FreeDriveTrigger()
    @ObservationIgnored var freeTimer: Task<Void, Never>?
    // NAV-17: free drive on graph cells when no region graph answers (CellFreeDrive.swift), and positioning that survives bad GPS (Positioning.swift)
    @ObservationIgnored let cellFree = CellFreeDrive()
    @ObservationIgnored var regionMisses = 0
    @ObservationIgnored let positioning = Positioning()
    var approximatePosition: CLLocationCoordinate2D?  // set while the position is dead-reckoned: drawn as a dot, with a chip
    @ObservationIgnored var freeCost = (n: 0, sum: 0.0, max: 0.0)
    @ObservationIgnored var location = LocationService()  // fix-intake rules (NAV-16)
    static let freeRouteID = -1                             // the horizon's "route" id in free drive, apart from every route's
    /// LB-068: the lane moment the car is in (nil outside one), and whether its lanes are drawn.
    var crosswalkID: String?  // "route-maneuver" of the turn a mapped crossing was found on, for the "Look for" line
    var laneStage: LaneStageState?
    @ObservationIgnored var lanePlanner: LaneStagePlanner?
    /// Debug override of the lane confidence (`-laneConfidence 0.9`, for screenshots). nil in normal use: the stage then takes
    /// the confidence of the lane estimate below.
    @ObservationIgnored var laneConfidence: Double? = UserDefaults.standard.string(forKey: "laneConfidence").flatMap(Double.init)
    /// LB-091: the lane estimate (LB-069) for the car's position on the route: which lane (nil under 80%: unknown) and how sure.
    /// nil outside a lane stretch (no lane data here). Published when the lane or the confidence (to 1%) changes.
    var laneEstimate: LaneEstimate?
    @ObservationIgnored var laneFeed: LaneFeed?
    @ObservationIgnored let laneMotion = LaneMotion()
    @ObservationIgnored var laneCost = (n: 0, sum: 0.0, max: 0.0)
    /// `-laneFeed NO`: the estimator is off (for measuring what it costs).
    @ObservationIgnored let laneFeedOn = UserDefaults.standard.object(forKey: "laneFeed") == nil || UserDefaults.standard.bool(forKey: "laneFeed")
    @ObservationIgnored var offRoute = OffRouteDetector()  // two fixes over 40 m off the line
    /// LB-199: the live-traffic overlay of the current trip and when its speeds were observed (seconds since 1970); reroutes reuse it
    /// with its age updated. nil: typical speeds (no key, live traffic off, no network, or nothing matched).
    @ObservationIgnored var traffic: (overlay: TrafficOverlay, observed: Double)?
    /// NAV-23b: when the overlay's tiles' max-age ends (seconds since 1970). Past it the overlay is not sent and the ETA carries no delay.
    @ObservationIgnored var trafficExpires = 0.0
    @ObservationIgnored var trafficGate = TrafficRefreshGate()
    /// NAV-2 (LB-200): the traffic reroute policy and its refresh loop while navigating (RouteModel+TrafficReroute.swift); `trafficNote` says what the last one did.
    @ObservationIgnored var trafficRR = TrafficRerouter()
    @ObservationIgnored var trafficLoop: Task<Void, Never>?
    var trafficNote: String?
    /// A faster route the last traffic check found, waiting for a quiet stretch; `fasterRoute` is the one put to the driver (`FasterRouteCard`).
    @ObservationIgnored var fasterWaiting: FasterRoute?
    @ObservationIgnored var fasterSpoken = false
    var fasterRoute: FasterRoute?

    var origin: CLLocationCoordinate2D? { start ?? here }
    var engine: Engine? { cellEngine ?? service.engine }
    var regionEngine: Engine? { service.engine }  // the installed region's graph, for voice and typed trips

    /// The route, the request it was made with and the part still ahead, for stops along the route (LB-063). nil without a route.
    var alongRoute: (route: Route, request: RouteRequest, from_m: Double)? {
        guard let r = route, r.edge_ids != nil, let a = r.geometry.coordinates.first, let b = r.geometry.coordinates.last else { return nil }
        var req = RouteRequest(origin: Coordinate(lat: a[1], lon: a[0]), destination: Coordinate(lat: b[1], lon: b[0]))
        req.vehicle = vehicle.request; req.options = avoid.request; req.departure_time = ISO8601DateFormatter().string(from: Date())
        let done = navigating ? progress.map { max(r.distance_m - $0.remaining_m, 0) } ?? 0 : 0
        return (r, req, min(done, max(r.distance_m - 100, 0)))
    }
    /// Geometry index of the upcoming maneuver: from the live position while navigating, else the first after `depart`.
    var nextManeuverIndex: Int? {
        guard let r = route, r.maneuvers.count > 2 else { return nil }
        return r.maneuvers[VoicePrompt.spokenStep(r.maneuvers, from: min(progress?.step ?? 1, r.maneuvers.count - 1))].geometry_index  // the turn the header shows
    }

    /// Opens the active region's graph and builds the snap index. False: nothing to route on (`engineState` says why).
    func openEngine() async -> Bool {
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
    func preparingProgress(_ f: Double) {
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
            if let n = args.string(forKey: "routeName") { destinationName = n }  // screenshots: the place the route is to
        }
        if let p = args.string(forKey: "stops")?.split(separator: ",").compactMap({ Double($0) }), p.count >= 2 {  // `-stops lat,lon,lat,lon`
            stops = stride(from: 0, to: p.count - 1, by: 2).map { Stop(coord: .init(latitude: p[$0], longitude: p[$0 + 1]), name: "Stop \($0 / 2 + 1)") }
        }
        DepartureOverride.shared.set(tripTime)  // NAV-22: -departAt / -arriveBy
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

    /// A long-press drops a pin with the address under it and the place card (NAV-21, US-18): Directions, From here, Add stop, Save, Share.
    /// While adding a stop with a destination chosen, it adds the stop directly, as before.
    func longPress(_ c: CLLocationCoordinate2D) {
        if movingCar { movingCar = false; return arrivalSession.parkHere(at: c, note: arrivalSession.parked?.note) }  // the car moves, the person does not
        if addingStop && destination != nil { return addStop(c, name: nil) }
        PlacePick.shared.drop(c)
    }

    /// Location updates: keep only notable moves, so a stream of updates does not redraw SwiftUI.
    func setHere(_ c: CLLocationCoordinate2D) {
        if let h = here, !LocationService.isNotableMove(from: h, to: c) { return }
        let first = here == nil
        here = c
        if start == nil && !navigating { overlayVersion += 1 }
        // A destination chosen before the first fix failed with "No start yet": plan it now that there is a start.
        if first && start == nil && !navigating && destination != nil && route == nil && error != nil && !busy { Task { await compute() } }
    }

    /// Every fix: while navigating, match it to a road and snap it to the route (LB-049), publish progress, and reroute
    /// after two fixes in a row on another road (or, with no road matched, more than 40 m off the line).
    func fix(_ loc: CLLocation) {
        if positioning.onTick == nil { positioning.onTick = { [weak self] in self?.deadReckon($0) }; positioning.onChange = { [weak self] in self?.positionChanged() } }
        guard positioning.take(loc, active: navigating || freeDrive) else { return }  // NAV-17: a fix the keeper does not believe is as if none came
        if navigating || freeDrive { BreakReminder.shared.note(loc) }  // how long the car has been driving
        handle(loc)
        DriveLogStore.shared.fix(loc, model: self)  // drive history: real fixes only, never the dead-reckoned ones
    }

    /// A believed fix, or the dead-reckoned estimate of a dropout (`deadReckon`).
    func handle(_ loc: CLLocation) {
        let t0 = CACurrentMediaTime()
        setHere(loc.coordinate)
        ReportStore.shared.note(loc)
        if loc.course >= 0 { heading = loc.course }
        carFix = loc
        if !positioning.approximate { arrivalSession.watchCar(loc, model: self) }  // parking saved by itself; also just after the drive
        guard navigating else { freeDriveFix(loc); reportsTick(loc); return }
        latestFix = loc
        guard let m = tracker?.update(GPSFix(loc), accuracy_m: loc.horizontalAccuracy) else { publishBadge(loc, graph: nil); return }
        DrivingHistoryStore.shared.observe(edge: m.road?.edge, graph: tracker?.matcher?.graph)  // LB-048: the turn actually taken (keyed by OSM ids, so any graph)
        let p = m.progress
        if p.step != progress?.step { overlayVersion += 1 }  // move the upcoming-turn highlight
        progress = p
        arrival = estimate(p)
        driveSpeed = max(loc.speed, 0)
        speechSpeed = loc.speed >= 0 ? loc.speed : nil
        updateSetOff(loc, p)  // before `speak`: the first words name the street to drive toward
        if pendingWhole != nil { Task { await switchToWhole() } }  // NAV-1b
        arrivalSession.fix(loc); arrivalSession.progress(p, model: self, at: loc.timestamp, accuracy_m: ArrivalLatch.accuracy(approximate: positioning.approximate, horizontalAccuracy: loc.horizontalAccuracy))  // NAV-24; a dead-reckoned position is not a fix: it never counts toward arrival, and resets the streak
        feedLanes(loc, p)
        refreshLaneStage()
        onProgress?(p)
        DriveActivity.shared.sync(self)  // the Lock Screen and the Dynamic Island
        TripResume.shared.note(self, loc: loc, cells: cellEngine != nil, stopsReached: stopsReached)  // NAV-14: saved for a kill or crash
        announceRoadWarning(speed_mps: loc.speed)  // LB-041: spoken road warnings, never over a turn prompt
        reportsTick(loc)
        if let g = matcher?.graph {  // LB-047: runs per fix on the road guidance already matched; changes nothing visible
            ahead = ahead ?? AheadGuidance(graph: g)
            ahead?.update(route: route, routeID: routeID, vehicle: vehicle.request, fix: GPSFix(loc), road: m.road,
                           history: DrivingHistoryStore.shared.history)  // #171: the learned turns, empty after Clear
        }
        publishBadge(loc, graph: matcher?.graph)
        let deviated = !arrivalSession.latched && offRoute.record(offset_m: m.offRouteOffset_m, at: GeoPoint(loc.coordinate), speed_mps: loc.speed,
                                        accuracy_m: loc.horizontalAccuracy)  // LB-049: on another road, or far off the line; LB-081: only while moving
        // in a car park or on a private drive there is no road to start a new route on: keep this one until there is
        let confirmed = deviated && RerouteGate.allows(roadNearby: m.roadNearby, offset_m: m.progress.offset_m, speed_mps: loc.speed)
        if confirmed { voice.offRoute(route: routeID, at: GeoPoint(loc.coordinate)) }  // LB-036: silence the old route for good, the reroute starts fresh
        else if deviated { voice.besideRoute() }
        if m.offRouteOffset_m <= offRoute.threshold_m {  // no new prompt on a fix that may be the first off-route one
            if !rerouting {
                voice.backOnRoute()  // a reroute that failed must not leave the voice silent on the old route
                lostRoute = false
                if let e = rerouteError { if error == e { error = nil }; rerouteError = nil }
            }
            speak(p)
        }
        if confirmed && !rerouting && CACurrentMediaTime() >= rerouteRetryAt { Task { await reroute(from: loc, road: m.road, since: t0) } }
    }


    /// The card at the start of a drive: a street to look for, while the way the car faces is not known.
    var startCard: SetOffWords? { navigating && setOff.asks && !(progress?.arrived ?? false) ? setOffWords : nil }
    /// The marker has no point while that is so. (A car moving off the route line is drawn along its own course: that is known.)
    var facingUnknown: Bool { navigating && setOff.state != .known && progress?.awayBearing == nil }

    private func updateSetOff(_ loc: CLLocation, _ p: GuidanceProgress) {
        guard setOff.state != .known, let r = route else { return }
        let traveled = max(r.distance_m - p.remaining_m, 0)
        if !positioning.approximate {  // a dead-reckoned course is not one the GPS saw
            setOff.update(course_deg: loc.course, speed_mps: loc.speed, route_deg: p.bearing, offset_m: p.offset_m, traveled_m: traveled)
        }
        guard setOff.asks else { return }
        let streets = matcher.flatMap { m in r.edge_ids.flatMap {
            SetOffStreets.of(graph: m.graph, edges: $0, startOffset_m: r.start_offset_m ?? 0, traveled_m: traveled, at: p.snappedPoint) } }
        let words = SetOffWords.of(streets, route_deg: p.bearing, offRoad: p.offset_m > MatchedRouteTracker.trust_m(accuracy_m: loc.horizontalAccuracy), state: setOff.state)
        if words != setOffWords { setOffWords = words }
    }


    func estimate(_ p: GuidanceProgress) -> Date {
        let now = Date.now.timeIntervalSinceReferenceDate
        estimator.update(remaining_s: (p.arrived ? 0 : p.remaining_s) + (stretch?.rest_s ?? 0), at: now)
        return Date(timeIntervalSinceReferenceDate: estimator.arrival ?? now)
    }

    /// `slowZone` as shares of the route's length, for the map: its line is measured a little differently from the engine's distances.
    var slowShare: ClosedRange<Double>? {
        guard navigating, let z = slowZone ?? spotZone, let m = route?.distance_m, m > 0 else { return nil }
        return min(z.lowerBound / m, 1)...min(z.upperBound / m, 1)
    }

    /// Hands the upcoming maneuver to the voice; what is said and when is `VoicePrompter.guide`.
    func speak(_ p: GuidanceProgress) {
        // Arrived still speaks the arrival (once): on a last stretch of a few metres the first fix there is already "arrived".
        // Not at the end of a long trip's first stretch, which is not the destination.
        guard let ms = route?.maneuvers, p.step < ms.count, !p.arrived || (ms[p.step].type == "arrive" && !routeIsPartial) else { return }
        let side = p.step > 0 && ms[VoicePrompt.spokenStep(ms, from: p.step)].type == "arrive" && !routeIsPartial ? arrivalSession.sideOfStreet(model: self)?.side : nil  // NAV-24
        let coaching = voice.settings.level.coaches  // ND-2
            ? VoiceGuide.CoachFix(traveled_m: max((route?.distance_m ?? 0) - p.remaining_m, 0), speed_mps: speechSpeed ?? legSpeed, offset_m: p.offset_m, lanesToMove: lanesToMove,
                                  moments: { DriveMoment.all(maneuvers: ms, warnings: self.roadWarningList) }) : nil
        voice.guide(route: routeID, maneuvers: ms, step: p.step, toStep_m: p.toStep_m, speed_mps: speechSpeed, at: p.snappedPoint,
                    features: route?.road_features, arrivalSide: side, endIsDestination: !routeIsPartial, coaching: coaching,
                    avoid: trapSides(p), start: setOffWords?.spoken, known: knownTurns)
        voice.sayLane(laneCue, route: routeID, toStep_m: p.toStep_m)  // after the turn prompt of the same fix, which goes first
        BreakReminder.shared.onRoute(self, progress: p)  // last: it waits for everything else
        if slowZone != voice.player.slowZone { slowZone = voice.player.slowZone; overlayVersion += 1 }
        if p.step > 0, ms[p.step].type == "arrive", !routeIsPartial {  // "In a quarter mile, your destination will be on the right"
            let prev = ms[p.step - 1]
            voice.arrivalAhead(route: routeID, side: side, toStep_m: p.toStep_m, legLength_m: prev.distance_m,
                               legSpeed: prev.duration_s > 0 ? prev.distance_m / prev.duration_s : 0, speed_mps: driveSpeed, at: p.snappedPoint)
        }
    }

    /// A tap on the driving header: the turn ahead and the one after it, said again.
    func sayAgain() {
        guard navigating, let ms = route?.maneuvers, let p = progress, !p.arrived, p.stopArrival == nil, !rerouting, !lostRoute else { return }
        voice.sayAgain(maneuvers: ms, step: p.step, toStep_m: p.toStep_m, endIsDestination: !routeIsPartial, avoid: trapSides(p))
    }

    /// Follows the current position from here on; a start pin is dropped, so reroutes start where the car is.
    func startNavigation() {
        guard let r = route else { return }
        altsCancel?.cancel(); altsCancel = nil  // #155: no alternatives are wanted from here on, and a reroute may follow soon
        start = nil; navigating = true; routes = []; offRoute.reset(); estimator.reset(); arrivalSession.begin(); overlayVersion += 1
        setOff = SetOff(); setOffWords = nil
        freeTrigger.update(speed_mps: nil, now: Date.now.timeIntervalSinceReferenceDate, routeActive: true); endFreeDrive(routeStarted: true)  // LB-046
        UIApplication.shared.isIdleTimerDisabled = true  // the map stays lit for the whole drive
        tracker = MatchedRouteTracker(route: r, line: line, matcher: matcher)
        laneFeed?.reset(); laneEstimate = nil
        if cellEngine != nil { CorridorPrefetcher.shared.start(along: line) }  // NAV-5 / WW-9
        NavBackground.shared.sync(navigating: true, freeDrive: false)  // NAV-9: fixes, indicator and voice continue when locked
        TripResume.shared.note(self, loc: nil, cells: cellEngine != nil, stopsReached: stopsReached)  // NAV-14
        startTrafficLoop()
        DriveActivity.shared.start(self)
        if let st = stretch, st.state != .planning { Task { await planRest() } }  // NAV-1b: ended and started again before the rest was planned
    }

    func stopNavigation() {
        stopActions = StopActions(); stopsAdding = []; stopsFailed = [:]; movingCar = false
        TripResume.shared.clear()  // NAV-14: ended on purpose, nothing to resume
        BreakReminder.shared.routeEnded()
        trafficLoop?.cancel(); trafficLoop = nil; trafficNote = nil; dropFasterRoute()
        CorridorPrefetcher.shared.stop()
        DrivingHistoryStore.shared.endTrip()
        arrivalSession.reset()
        DriveActivity.shared.end()
        UIApplication.shared.isIdleTimerDisabled = freeDrive
        navigating = false; lostRoute = false; stopsReached = 0; tracker = nil; progress = nil; arrival = nil; speedBadge = nil; laneStage = nil; voice.stop(); slowZone = nil; overlayVersion += 1
        setOff = SetOff(); setOffWords = nil
        restTask?.cancel()
        if pendingWhole != nil { Task { await switchToWhole() } }  // NAV-1b: nothing to wait for any more
        laneMotion.stop(); laneFeed?.reset(); laneEstimate = nil
        NavBackground.shared.sync(navigating: false, freeDrive: freeDrive)
        if !freeDrive { positioning.stop() }  // NAV-17
        if !line.isEmpty { camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: line) }
    }


    func setRoute(_ r: Route) {
        dropFasterRoute()  // it was a way out of the route being replaced
        let behind = DrivenRoute.prefix(line.map(GeoPoint.init), metres: drivenDrawn_m)  // of the old line, before it goes
        if behind.count > 1 { drivenTrail.append(behind.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }) }
        route = r
        estimator.traffic = TrafficDelay(route: r, requestedAt: Date().timeIntervalSince1970, expiresAt: trafficExpires)?.hook()  // LB-053 hook: the live delay still ahead, until its max-age ends (NAV-23b)
        line = r.geometry.coordinates.map { .init(latitude: $0[1], longitude: $0[0]) }
        planned = (stops, destination, destinationName); replacedStretch = nil
        settleStopsAdded()
        lostRoute = false; rerouteError = nil
        setOff.newRoute(); setOffWords = nil
        routeID += 1; overlayVersion += 1; slowZone = nil
        lanePlanner = LaneStagePlanner(route: r); laneStage = nil
        rebuildLaneFeed(hasMotion: SimDrive.shared.active ? SimDrive.shared.laneMotion : laneMotion.available)  // LB-091: a new route is a new estimate
        if navigating { tracker = MatchedRouteTracker(route: r, line: line, matcher: matcher) }
    }


    func clearRoute() {
        seq += 1; asks += 1; routeWaiting = false; replacedStretch = nil; altsCancel?.cancel(); cellCancel?.cancel(); busyNote = nil; overlayVersion += 1; route = nil; line = []; routes = []; error = nil; timing = nil; busy = false; traffic = nil; stretch = nil; stretchWanted = nil; forgetRest()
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


    func compute() async {
        guard let o = origin, let d = destination else {
            error = "Your location is not known yet. Press and hold the map, then choose From here to set a start."
            return
        }
        // WW-19: the road data and search cover the manifest's coverage only; say so instead of failing with a vague error.
        if ([o, d] + stops.map(\.coord)).contains(where: { !WorldCoverage.shared.contains($0) }) {
            seq += 1
            if keepDriving(OutsideCoverage.route) { return }
            busy = false; route = nil; line = []; routes = []; overlayVersion += 1
            error = OutsideCoverage.route
            return
        }
        let points = [o, d] + stops.map(\.coord)
        let regionReady: Bool
        asks += 1
        let asked = asks
        if case .ready = engineState {
            regionReady = await service.covers(points)
            guard asked == asks else { return }  // cleared, or a newer request came, while the engine was busy
        } else {
            // the engine is still preparing (or a region reloads): route as soon as it is ready (#182). With no region graph at all, the
            // graph cells answer.
            if isPreparing { routeWaiting = true; error = nil; return }
            guard CellDirections.enabled else { return }
            regionReady = false
        }
        if !vehicle.missing.isEmpty {
            seq += 1
            if keepDriving("Vehicle profile needs its \(vehicle.missing.joined(separator: " and ")) before routing.") { return }
            route = nil; line = []; routes = []; overlayVersion += 1
            error = "Vehicle profile needs its \(vehicle.missing.joined(separator: " and ")) before routing."
            return
        }
        seq += 1
        let mine = seq
        let gen = DepartureOverride.shared.generation  // NAV-25b: the timing this request was made for (#372)
        let passed = navigating ? StopNumbering.passed(route: route, step: progress?.step ?? 0) : 0  // before the await: the route and step it reads are the ones the request was made for
        altsCancel?.cancel(); altsCancel = nil  // #145: alternatives for the old request are no longer wanted
        if navigating && stretch != nil { replacedStretch = stretch }  // a failed replan must know the route shown is only a first stretch
        cellCancel?.cancel(); cellCancel = nil; busyNote = nil; stretch = nil; stretchWanted = nil; forgetRest()
        busy = true; error = nil
        // #145: the best route first, without alternatives; they follow in the background.
        // #161: while navigating, stops already reached are not routed again and the rest keep their original numbers.
        let via = remainingStops(passed: passed)
        // A route asked for on the move, or a stop added mid-drive, must not start with a U-turn (LB-034). Not from a chosen point,
        // nor for a later departure.
        let heading: Double? = start != nil || DepartureOverride.shared.departure() != nil ? nil : carFix.flatMap {
            StartHeading.of(course_deg: $0.course, speed_mps: $0.speed, age_s: -$0.timestamp.timeIntervalSinceNow, navigating: navigating) }
        var regional: RouteResponse?, wallMs = 0.0
        if regionReady || (!CellDirections.enabled) {
            let r = await service.route(o, d, vehicle: vehicle.request, options: planOptions, heading: heading, via: via, traffic: navigating && cellEngine == nil ? currentTraffic : nil)
            guard mine == seq, let got = r.0 else { return }  // a newer request replaced this one
            (regional, wallMs) = (got, r.1)
        }
        var joined: Engine?
        // The region graph's answer stands, "no legal route for this vehicle" included. Graph cells are asked when it has no roads for the trip.
        if CellDirections.enabled, regional == nil || regional?.error.map({ Self.beyondRegion.contains($0.code) }) == true {
            let cancel = RouteService.Cancel()
            cellCancel = cancel
            busyNote = "Getting the roads for this trip…"
            let t0 = CACurrentMediaTime(), t1 = Date.timeIntervalSinceReferenceDate
            if !navigating && DepartureOverride.shared.departure() == nil { stretchWanted = mine }  // "set off now" is for a trip that starts now
            let out = await CellDirections.shared.route(service.request(o, d, vehicle: vehicle.request, options: planOptions, heading: heading, via: via), cancel: cancel,
                early: { f in Task { @MainActor [weak self] in await self?.showStretch(f, request: mine, began: t1) } },
                progress: { p in Task { @MainActor [weak self] in self?.showProgress(p, request: mine) } })
            guard mine == seq else { return }
            stretchWanted = nil
            busyNote = nil; wallMs = (CACurrentMediaTime() - t0) * 1000
            switch out {
            case .cancelled: if cellCancel === cancel { busy = false }; return  // else a reroute from the first stretch took over
            case .offline:
                if stretch != nil, navigating { busy = false; restFailed(.noConnection); return }  // already on the first stretch
                stretch = nil
                if regional == nil {
                    if keepDriving(CellDirections.offlineMessage) { return }
                    busy = false; route = nil; line = []; routes = []; overlayVersion += 1
                    error = CellDirections.offlineMessage
                    return
                }  // inside the region's box with no connection: the region graph's own message below
            case .refused(let code, let message):
                if stretch != nil, navigating { busy = false; restFailed(.refused); return }
                stretch = nil
                if regional == nil || code == "trip_too_long" {
                    if keepDriving(CellDirections.message(code: code, message, from: (o.latitude, o.longitude), to: (d.latitude, d.longitude))) { return }
                    busy = false; route = nil; line = []; routes = []; overlayVersion += 1
                    error = CellDirections.message(code: code, message, from: (o.latitude, o.longitude), to: (d.latitude, d.longitude))
                    return
                }
            case .answer(let answer, let e):
                regional = answer; joined = e
            }
        }
        guard let resp = regional else { return }
        if stretch != nil, navigating {  // NAV-1b: the car is on the first stretch
            busy = false
            guard let r = resp.route else { restFailed(.refused); return }
            timing = String(format: "route %.0f ms (engine %.0f ms)", wallMs, resp.meta.compute_ms)
            if let n = destinationName { PlacesStore.shared.addRecent(Place(name: n, coord: d)) }
            await takeWhole(r, joined, passed: passed)
            return
        }
        if resp.route != nil, joined !== cellEngine {
            await adopt(joined)
            guard mine == seq else { return }
        }
        busy = false
        timing = String(format: "route %.0f ms (engine %.0f ms)", wallMs, resp.meta.compute_ms)
        print("ROUTE_FIRST", timing!)
        if let r = resp.route {
            // Beginner: the calmer route and the fastest are both in this first answer, so nothing has to be searched twice.
            // "Avoid hard lefts" answers the same way when it changed the route: the one without its hard lefts, then the fastest.
            // So does a usual way that is not the fastest.
            routes = (r.tradeoff != nil || r.lefts?.chosen == "changed" || r.usual != nil ? resp.routes : nil) ?? [r]; selected = 0
            StopNumbering.commit(passed: passed, stops: &stops, reached: &stopsReached)  // reached stops are not routed again
            setRoute(r)
            stretchDone()
            if navigating, let fix = latestFix {  // the step and distance on screen belong to the old route until this
                progress = tracker?.update(GPSFix(fix), accuracy_m: fix.horizontalAccuracy)?.progress
                offRoute.reset(anchor: GeoPoint(fix.coordinate))
            }
            if let n = destinationName { PlacesStore.shared.addRecent(Place(name: n, coord: d)) }  // LB-054: recents
            if !navigating { camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: line) }
            if !navigating { traffic = nil }
            if !navigating {  // NAV-2: on the graph the route was planned on, region or cells
                Task {
                    let r = await refineArriveBy(mine, gen, r, o, d)  // NAV-22: arrive-by finds its departure first
                    await applyLiveTraffic(mine, r, o, d, heading: heading)  // LB-199: then the same request again with live speeds, when there is a key
                    // LB-050: none with stops. A calm request has no other alternatives, and asking joins every road again for nothing.
                    // A route changed to avoid hard lefts, or a usual way, already has the fastest beside it.
                    let pair = routes.count > 1 && (routes.first?.lefts?.chosen == "changed" || routes.first?.usual != nil)
                    if stops.isEmpty && !pair && (planOptions?.calm != true || (traffic != nil && routes.count == 1)) { await addAlternatives(mine, o, d, heading: heading) }
                    else if routes.count > 1 && mine == seq { fitChoices() }
                }
            }
        } else {
            if keepDriving(Self.message(resp.error)) { return }
            route = nil; line = []; routes = []
            error = Self.message(resp.error)
        }
        overlayVersion += 1
    }

    /// A replan that fails while driving (a stop added with no signal, say) must not take away the road being driven: keep the
    /// route, put the stops and destination back as that route has them, and say why for a while.
    private func keepDriving(_ why: String) -> Bool {
        guard navigating, route != nil else { return false }
        busy = false; busyNote = nil; error = why; overlayVersion += 1
        if let p = planned { stops = p.stops; destination = p.destination; destinationName = p.name }
        settleStopsAdded()
        // Only a first stretch of the trip is on screen: say so again (its end is not the destination) and go on planning the rest.
        if let s = replacedStretch { stretch = s; replacedStretch = nil }
        if stretch != nil { Task { await planRest() } }  // also when refused before it was set aside: its planning was made stale
        Task { try? await Task.sleep(for: .seconds(20)); if error == why { error = nil } }
        return true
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
    func flyTest(seconds: Double, routing: Bool) async {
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