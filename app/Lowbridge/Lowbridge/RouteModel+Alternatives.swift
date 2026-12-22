import CoreLocation
import Foundation
import LowbridgeEngine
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

    /// Asks for alternatives in the background (#145) and adds them after the route already shown. The shown route and the
    /// selection stay as they are; a result for a request that has since changed (`seq`) or started navigating is dropped.
    func addAlternatives(_ mine: Int, _ o: CLLocationCoordinate2D, _ d: CLLocationCoordinate2D) async {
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
    var currentTraffic: TrafficOverlay? {
        guard var t = traffic?.overlay, let at = traffic?.observed else { return nil }
        t.age_s = max(0, (Date().timeIntervalSince1970 - at).rounded())
        return t
    }

    /// LB-199: fetches flow tiles for the first 40 min of the route just shown (typical speeds), matches them on the device and
    /// asks for the route again with them. Without a key, with live traffic off or no network, nothing changes. The route
    /// shown is replaced only if the request is still current.
    func applyLiveTraffic(_ mine: Int, _ typical: Route, _ o: CLLocationCoordinate2D, _ d: CLLocationCoordinate2D) async {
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
}
