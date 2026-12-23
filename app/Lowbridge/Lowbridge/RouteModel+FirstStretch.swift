import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance

/// The part of a long trip that is planned first (NAV-1b): guidance for the first tens of kilometres while the rest is being planned.
struct StretchInfo: Equatable {
    /// After the stretch, from the highway network alone.
    var rest_s: Double, rest_m: Double
    /// `noConnection`, `refused`: the rest could not be planned, and is tried again. `waiting`: it is planned, and takes over when the next turns are not too close.
    enum State { case planning, noConnection, refused, waiting }
    var state = State.planning
}

/// The whole route, when it came while driving (RouteSwitch).
struct PendingWhole {
    let route: Route, line: [GeoPoint], engine: Engine?, passed: Int
}

/// A coast-to-coast trip reads well over 100 MB of roads before it is planned to the end. The engine's `FirstStretch` gives the way out of town from
/// a few cells: it is shown and can be started at once, and the whole route takes its place when it is ready.
extension RouteModel {
    /// The first stretch of request `mine` is known: show it, unless the whole route is already there or the request has changed.
    func showStretch(_ f: FirstStretch, request mine: Int, began: Double) async {
        guard mine == seq, stretchWanted == mine, let r = f.response.route else { return }
        // driving on the first stretch already, and on it: a longer one takes over by the same rule as the whole route
        if navigating, !rerouting, stretch != nil, switchDecision(to: r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }) != .now { return }
        await adopt(f.engine)
        guard mine == seq, stretchWanted == mine else { return }  // the whole route came meanwhile, and adopts its own graph
        stretch = StretchInfo(rest_s: f.restSeconds, rest_m: f.restKm * 1000)
        routes = [r]; selected = 0
        setRoute(r)
        if !navigating { camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: line) }
        NSLog("CELL_STRETCH shown after %.1f s: %.0f km, %.1f MB, about %.0f min in all", Date.timeIntervalSinceReferenceDate - began, r.distance_m / 1000,
              Double(f.stats.fetchedBytes) / 1e6, (r.duration_s + f.restSeconds) / 60)
        if !navigating, UserDefaults.standard.bool(forKey: "startOnStretch") {  // debug: `-startOnStretch YES` presses Start as soon as it can be, and writes the way to drive
            try? line.map { "\($0.latitude),\($0.longitude)" }.joined(separator: "\n").write(to: URL.documentsDirectory.appending(path: "stretch-line.txt"), atomically: true, encoding: .utf8)
            startNavigation()
        }
    }

    func showProgress(_ p: CellPlanProgress, request mine: Int) {
        guard mine == seq, busy, p.bytesWanted > 0 else { return }
        let mb = { (b: Int) in String(format: "%.0f", (Double(b) / 1e6).rounded(.up)) }
        let what = stretch == nil ? "Getting the roads for this trip" : "Planning the rest of the trip"
        busyNote = p.bytesRead < p.bytesWanted ? "\(what): \(mb(p.bytesRead)) of about \(mb(p.bytesWanted)) MB" : "\(what)…"
    }

    /// What the driver reads while only the first stretch is planned.
    var stretchNote: String? {
        guard let st = stretch, let r = route else { return nil }
        let first = "Only the first \(RoutePanel.distance(r.distance_m)) of the trip are planned."
        switch st.state {
        case .planning: return busyNote ?? "Planning the rest of the trip…"
        case .noConnection: return first + " No connection for the rest; trying again."
        case .refused: return first + " The rest could not be planned yet; trying again further on."
        case .waiting: return "The whole trip is planned. It takes over after the next turns."
        }
    }

    // MARK: the whole route comes while driving

    /// Keeps the whole route until it can take over safely; asked again with every fix.
    func takeWhole(_ r: Route, _ e: Engine?, passed: Int) async {
        restLoaded = e != nil
        pendingWhole = PendingWhole(route: r, line: r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }, engine: e, passed: passed)
        await switchToWhole()
    }

    func switchDecision(to whole: [GeoPoint]) -> RouteSwitch.Decision {
        guard navigating, let r = route, let p = progress else { return .now }  // no fix yet: the car is still at the start
        return RouteSwitch.decide(early: line.map { GeoPoint($0) }, whole: whole, car: p.snappedPoint, along_m: r.distance_m - p.remaining_m, speed_mps: driveSpeed)
    }

    func switchToWhole() async {
        guard let w = pendingWhole, stretch != nil, !switching, !rerouting else { return }
        switch switchDecision(to: w.line) {
        case .wait(let m):
            if stretch?.state != .waiting { NSLog("CELL_STRETCH the whole route parts in %.0f m at %.0f m/s: not yet", m, driveSpeed) }
            stretch?.state = .waiting
        case .elsewhere:
            NSLog("CELL_STRETCH the whole route is not where the car is: planning from here")
            pendingWhole = nil
            await planRest()
        case .now:
            switching = true
            await adopt(w.engine)
            switching = false
            guard pendingWhole != nil, stretch != nil, !rerouting else { return }  // ended, or off the route, meanwhile
            pendingWhole = nil
            seq += 1
            StopNumbering.commit(passed: w.passed, stops: &stops, reached: &stopsReached)
            routes = navigating ? [] : [w.route]; selected = 0
            error = nil
            setRoute(w.route)
            stretchDone()
            overlayVersion += 1
        }
    }

    /// The rest of the trip could not be planned: guidance goes on on the first stretch, the driver is told, and it is tried again from further along.
    func restFailed(_ why: RestRetry.Failure) {
        guard stretch != nil else { return }
        stretch?.state = why == .noConnection ? .noConnection : .refused
        error = nil
        let wait = restRetry.wait_s(after: why)
        NSLog("CELL_STRETCH the rest is not planned (%@): again in %.0f s", why == .noConnection ? "no connection" : "refused", wait)
        restTask?.cancel()
        restTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await self?.planRest()
        }
    }

    /// Plans the whole trip from where the car is on the first stretch, which goes on being driven.
    func planRest() async {
        guard navigating, stretch != nil, pendingWhole == nil, !rerouting, !busy, let d = destination, let r = route,
              let from = progress.map({ CLLocationCoordinate2D(latitude: $0.snappedPoint.latitude, longitude: $0.snappedPoint.longitude) }) ?? here else { return }
        stretch?.state = .planning
        let mine = seq, t1 = Date.timeIntervalSinceReferenceDate, passed = StopNumbering.passed(route: r, step: progress?.step ?? 0), cancel = RouteService.Cancel()
        cellCancel?.cancel(); cellCancel = cancel
        busy = true
        stretchWanted = (progress?.remaining_m ?? .infinity) < 15_000 ? mine : nil  // near its end the first stretch is made longer
        let rq = service.request(from, d, vehicle: vehicle.request, options: avoid.request, heading: progress?.bearing, via: remainingStops(passed: passed))
        let out = await CellDirections.shared.route(rq, reroute: restLoaded, cancel: cancel,
            early: { f in Task { @MainActor [weak self] in await self?.showStretch(f, request: mine, began: t1) } },
            progress: { p in Task { @MainActor [weak self] in self?.showProgress(p, request: mine) } })
        guard cellCancel === cancel else { return }  // a newer request has taken over
        busy = false; busyNote = nil; stretchWanted = nil
        guard navigating, mine == seq, stretch != nil else { return }
        switch out {
        case .cancelled: return
        case .offline: restFailed(.noConnection)
        case .refused: restFailed(.refused)
        case .answer(let a, let e): if let r = a.route { await takeWhole(r, e, passed: passed) } else { restFailed(.refused) }
        }
    }

    /// Another trip, or none.
    func forgetRest() {
        restTask?.cancel(); restTask = nil; pendingWhole = nil; restLoaded = false; restRetry = RestRetry()
    }

    /// The whole route replaced the first stretch, perhaps on the road already: the car is somewhere along it.
    func stretchDone() {
        stretchWanted = nil
        guard stretch != nil else { return }
        stretch = nil; forgetRest()
        guard navigating else { return }
        NSLog("CELL_STRETCH replaced while driving: the whole route is %.0f km", (route?.distance_m ?? 0) / 1000)
        tracker?.seekOnFirstFix = true
        offRoute.reset(); estimator.reset()
        CorridorPrefetcher.shared.start(along: line)
        startTrafficLoop()
    }
}
