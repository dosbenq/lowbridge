import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeRegions
import Observation
import QuartzCore

/// Reroute policy: how a confirmed off-route fix becomes a new route, and the switch of guidance to the graph that route is on.
/// Split out of Routing.swift (NAV-16); no behaviour change.
extension RouteModel {
    /// Routes again from the fix that went off the route: from the matched road and its direction when there is one under
    /// the fix (LB-049; the raw fix may be nearer the road just left), else from the raw fix and its course. `since`: when that
    /// fix arrived; the logged time runs from then until the new route and its first progress are published.
    func reroute(from loc: CLLocation, road: RoadMatch?, since t0: Double) async {
        guard let d = destination else { return }
        rerouting = true; lostRoute = true
        dropFasterRoute()
        let bg = NavBackground.shared.beginTask("reroute"); NavBackground.shared.noteReroute()  // NAV-9: finish even if the app leaves the front now
        defer { rerouting = false; NavBackground.shared.endTask(bg) }
        pendingWhole = nil; restTask?.cancel()  // NAV-1b: the car left the first stretch; the trip is planned from here
        altsCancel?.cancel(); altsCancel = nil  // #155: a background alternatives search must not hold the engine queue

        // Stops already reached are dropped; the reroute goes through the rest (LB-051).
        let passed = StopNumbering.passed(route: route, step: progress?.step ?? 0)
        let road = road.flatMap { $0.distance_m <= MatchedRouteTracker.trust_m(accuracy_m: loc.horizontalAccuracy) ? $0 : nil }
        let from: CLLocationCoordinate2D = road.map { .init(latitude: $0.lat, longitude: $0.lon) } ?? loc.coordinate
        let heading = road?.bearing_deg ?? (loc.course >= 0 && loc.speed > 1 ? loc.course : nil)  // LB-034: no U-turn after a missed turn
        let via = remainingStops(passed: passed)  // original stop numbers (#121)
        var resp: RouteResponse?, joined: Engine?
        let asked = seq  // a stop or destination chosen while this runs wins: its route must not be replaced by this one
        if cellEngine == nil {
            (resp, _) = await service.route(from, d, vehicle: vehicle.request, options: avoid.request, heading: heading, via: via, traffic: currentTraffic)
            guard navigating, asked == seq else { return }
            // off the region's roads (over the state line): the graph cells answer
            if CellDirections.enabled, let code = resp?.error?.code, Self.beyondRegion.contains(code) { resp = nil } else if resp == nil { return }
        }
        if resp == nil {
            let cancel = RouteService.Cancel()
            cellCancel?.cancel(); cellCancel = cancel
            let mine = seq, t1 = Date.timeIntervalSinceReferenceDate
            // on the first stretch the whole trip was still being planned from where it began: that is cancelled above, and planned from here instead
            if stretch != nil { stretchWanted = mine; busy = true }
            var rq = service.request(from, d, vehicle: vehicle.request, options: avoid.request, heading: heading, via: via)
            rq.traffic = cellEngine != nil ? currentTraffic : nil  // NAV-2: the overlay goes only to a request answered on the loaded graph
            let out = await CellDirections.shared.route(rq, reroute: cellEngine != nil && (stretch == nil || restLoaded), cancel: cancel,
                early: { f in Task { @MainActor [weak self] in await self?.showStretch(f, request: mine, began: t1) } },
                progress: { p in Task { @MainActor [weak self] in self?.showProgress(p, request: mine) } })
            busy = false; busyNote = nil; stretchWanted = nil
            guard navigating, mine == seq else { return }
            switch out {
            case .cancelled: return
            case .offline:
                rerouteRetryAt = CACurrentMediaTime() + 10  // not on every fix
                if stretch != nil { restFailed(.noConnection) } else { rerouteFailed(OfflineText.rerouteNeedsRoads) }
                return
            case .refused(let code, let message):
                rerouteRetryAt = CACurrentMediaTime() + 10
                if stretch != nil { restFailed(.refused) } else { rerouteFailed(CellDirections.message(code: code, message, from: (from.latitude, from.longitude), to: (d.latitude, d.longitude))) }
                return
            case .answer(let answer, let e):
                resp = answer; joined = e
            }
        }
        guard navigating, let resp else { return }
        guard let r = resp.route else {
            rerouteRetryAt = CACurrentMediaTime() + 10  // no route from here (a vehicle limit, say): not on every fix
            rerouteFailed(Self.message(resp.error))
            return
        }
        let mine = seq
        if let joined, joined !== cellEngine {
            await adopt(joined)
            guard navigating, mine == seq else { return }
        }
        error = nil; rerouteRetryAt = 0
        seq += 1  // a route still being computed for the old origin must not replace this one
        StopNumbering.commit(passed: passed, stops: &stops, reached: &stopsReached)
        setRoute(r)
        stretch = nil; forgetRest()
        if cellEngine != nil { CorridorPrefetcher.shared.start(along: line) }
        estimator.reset()  // new route: its own estimate, no smoothing from the old one
        // where the car is now, not where it was when this began: the older fix would put it back and send the matcher back in time
        let now = latestFix ?? loc
        progress = tracker?.update(GPSFix(now), accuracy_m: now.horizontalAccuracy)?.progress
        if let p = progress { arrival = estimate(p); speak(p) }
        offRoute.reset(anchor: GeoPoint(loc.coordinate))  // LB-081: drift from here is judged by movement
        timing = String(format: "reroute %.0f ms (engine %.0f ms)", (CACurrentMediaTime() - t0) * 1000, resp.meta.compute_ms)
        print("REROUTE", timing!, "from", loc.coordinate.latitude, loc.coordinate.longitude)
    }

    private func rerouteFailed(_ why: String) { error = why; rerouteError = why }

    /// Error codes that say the region graph does not have the roads for a request, rather than that no route exists.
    static let beyondRegion: Set<String> = ["out_of_region", "no_road_nearby", "no_route"]

    /// Switches guidance to the graph the next route's edge ids belong to: `nil` for the region graph, else a join of graph cells.
    func adopt(_ joined: Engine?) async {
        if let t = traffic {  // NAV-2: an overlay is for one graph's edge ids; between two joins it is carried over by (way, nodes)
            if let old = engine, let e = joined, old !== e { traffic = (e.translate(t.overlay, from: old), t.observed) } else { traffic = nil }
        }
        cellEngine = joined
        ahead = nil
        cellFree.release()  // NAV-17: the route's joined graph is the one in memory now
        if let e = joined { matcher = await Task.detached(priority: .userInitiated) { e.makeMatcher() }.value }
        else { matcher = await service.matcher() }
        matcher?.vehicle = vehicle.request
    }
}
