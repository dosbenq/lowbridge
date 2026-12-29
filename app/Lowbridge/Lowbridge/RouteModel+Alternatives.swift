import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeTripPlanner
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeRegions
import Observation
import QuartzCore

/// Alternatives (#145, LB-050) and live traffic (LB-199), both computed after the first route is shown.
/// Split out of Routing.swift (NAV-16); no behaviour change.
extension RouteModel {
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

    /// A route request on the graph the shown route belongs to (NAV-2): the region graph, or the roads the cell route loaded.
    func routeOnCurrent(_ o: CLLocationCoordinate2D, _ d: CLLocationCoordinate2D, heading: Double? = nil, via: [Coordinate], alternatives: Int = 0,
                        traffic: TrafficOverlay?, cancel: RouteService.Cancel) async -> RouteResponse? {
        if cellEngine == nil {
            return await service.route(o, d, vehicle: vehicle.request, options: planOptions, heading: heading, via: via, alternatives: alternatives, traffic: traffic, cancel: cancel).0
        }
        var req = service.request(o, d, vehicle: vehicle.request, options: planOptions, heading: heading, via: via)
        req.traffic = traffic
        if alternatives > 0 { req.options?.alternatives = alternatives }
        return await CellDirections.shared.routeLoaded(req, on: cellEngine, cancel: cancel)?.0
    }

    /// Asks for alternatives in the background (#145) and adds them after the route already shown. The shown route and the
    /// selection stay as they are; a result for a request that has since changed (`seq`) or started navigating is dropped.
    /// On a cell route (NAV-2) the alternatives come from a wider join, whose graph guidance then follows: the engine, its matcher,
    /// the overlay and the route list are switched in one synchronous step, and the join is committed only then.
    func addAlternatives(_ mine: Int, _ o: CLLocationCoordinate2D, _ d: CLLocationCoordinate2D, heading: Double? = nil) async {
        let cancel = RouteService.Cancel()
        altsCancel = cancel
        let t0 = CACurrentMediaTime()
        var wide: (engine: Engine, matcher: MapMatcher?, traffic: (overlay: TrafficOverlay, observed: Double)?)?
        if let old = cellEngine {
            var req = service.request(o, d, vehicle: vehicle.request, options: planOptions, heading: heading, via: [])
            req.options?.alternatives = 3
            guard let (_, w) = await CellDirections.shared.alternatives(req, cancel: cancel), mine == seq, !cancel.isCancelled, !navigating else { await CellDirections.shared.discardWide(); return }
            let moved = traffic.map { (w.translate($0.overlay, from: old), $0.observed) }  // edge ids of the wider graph
            let m = await Task.detached(priority: .userInitiated) { w.makeMatcher() }.value
            wide = (w, m, moved)
        }
        var rq = service.request(o, d, vehicle: vehicle.request, options: planOptions, heading: heading, via: [])
        rq.options?.alternatives = 3
        if let w = wide {
            rq.traffic = w.traffic.flatMap { TrafficExpiry.current($0.overlay, observed: $0.observed, expires: trafficExpires, now: Date().timeIntervalSince1970) }
        } else { rq.traffic = currentTraffic }
        let resp: RouteResponse?
        if let w = wide { resp = await CellDirections.shared.routeLoaded(rq, on: w.engine, cancel: cancel)?.0 }
        else if cellEngine != nil { resp = await CellDirections.shared.routeLoaded(rq, on: cellEngine, cancel: cancel)?.0 }
        else { resp = await service.route(o, d, vehicle: vehicle.request, options: planOptions, heading: heading, alternatives: 3, traffic: currentTraffic, cancel: cancel).0 }
        if let w = wide {
            guard mine == seq, !cancel.isCancelled, !navigating, let rs = resp?.routes ?? resp?.route.map({ [$0] }) else { await CellDirections.shared.discardWide(); return }
            matcher = w.matcher; matcher?.vehicle = vehicle.request; ahead = nil
            cellEngine = w.engine; traffic = w.traffic
            routes = rs; selected = 0; setRoute(rs[0])
            timing = (timing ?? "") + String(format: " · alternatives +%.0f ms", (CACurrentMediaTime() - t0) * 1000)
            print("ROUTE_ALTS", String(format: "%.0f ms, %d alternatives", (CACurrentMediaTime() - t0) * 1000, rs.count - 1))
            overlayVersion += 1
            await CellDirections.shared.commitWide(w.engine)
            fitChoices()  // NAV-22: the alternatives are on the map too
            return
        }
        let ms = (CACurrentMediaTime() - t0) * 1000
        guard mine == seq, !cancel.isCancelled, !navigating, let alts = resp?.routes, alts.count > 1, selected == 0, routes.count == 1 else { return }
        routes += alts.dropFirst()  // alts[0] is the route already shown
        timing = (timing ?? "") + String(format: " · alternatives +%.0f ms", ms)
        print("ROUTE_ALTS", String(format: "%.0f ms, %d alternatives", ms, alts.count - 1))
        overlayVersion += 1  // the map draws the grey lines
        fitChoices()  // NAV-22
    }

    /// The overlay to send now: the trip's, with its age brought up to date (the engine drops it past 30 min).
    var currentTraffic: TrafficOverlay? {
        guard let t = traffic else { return nil }
        return TrafficExpiry.current(t.overlay, observed: t.observed, expires: trafficExpires, now: Date().timeIntervalSince1970)  // NAV-23b: nil once max-age has run out
    }

    /// LB-199: fetches flow tiles for the first 40 min of the route just shown (typical speeds), matches them on the device and
    /// asks for the route again with them. Without a key, with live traffic off or no network, nothing changes. The route
    /// shown is replaced only if the request is still current.
    func applyLiveTraffic(_ mine: Int, _ typical: Route, _ o: CLLocationCoordinate2D, _ d: CLLocationCoordinate2D, heading: Double? = nil) async {
        guard let key = TrafficFeed.activeKey, let engine, DepartureOverride.shared.departure() == nil else { return }  // NAV-22: live speeds are for leaving now
        let t0 = CACurrentMediaTime()
        TrafficFeed.fixture?.arm(route: typical)
        guard let got = await TrafficFeed.live.overlay(for: typical, engine: engine, key: key), mine == seq, !navigating else { return }
        traffic = (got.overlay, Date().timeIntervalSince1970 - got.overlay.age_s); trafficExpires = got.expires
        let resp = await routeOnCurrent(o, d, heading: heading, via: remainingStops(passed: 0), traffic: currentTraffic, cancel: RouteService.Cancel())
        guard mine == seq, !navigating, let r = resp?.route else { return }
        routes = (r.usual != nil ? resp?.routes : nil) ?? [r]; selected = 0  // a usual way keeps the fastest beside it
        setRoute(r)
        timing = (timing ?? "") + String(format: " · traffic +%.0f ms (%d tiles)", (CACurrentMediaTime() - t0) * 1000, got.tiles)
        overlayVersion += 1
    }
}
