import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import Observation
import QuartzCore

/// Reroute on live traffic and closures while driving (LB-200, NAV-2): refreshes the flow tiles ahead of the car and takes a route that saves
/// enough, or avoids a closed road ahead. Policy and decision in `TrafficRerouter` (LowbridgeGuidance); this is the wiring.
extension RouteModel {
    /// `-trafficRefresh <s>` (default 180) and `-trafficMinSaving <s>` (default 120) set the policy; see TrafficRerouter.
    static var trafficConfig: TrafficRerouteConfig {
        var c = TrafficRerouteConfig(); let d = UserDefaults.standard
        if d.double(forKey: "trafficRefresh") > 0 { c.refresh_s = d.double(forKey: "trafficRefresh") }
        if d.double(forKey: "trafficMinSaving") > 0 { c.minSaving_s = d.double(forKey: "trafficMinSaving") }
        if d.double(forKey: "trafficMinRemaining") > 0 { c.minRemaining_s = d.double(forKey: "trafficMinRemaining") }
        return c
    }

    /// While navigating with live traffic available (a key, or the fixture), refreshes the flow tiles ahead every `refresh_s` and
    /// reroutes when another route saves enough or a road ahead is closed. Without a key nothing is requested.
    func startTrafficLoop() {
        trafficLoop?.cancel(); trafficLoop = nil
        guard TrafficFeed.activeKey != nil else { return }
        TrafficFeed.fixture?.startDrive()
        trafficRR = TrafficRerouter(config: Self.trafficConfig)
        trafficRR.begin(now: Date().timeIntervalSince1970)
        trafficGate = TrafficRefreshGate()
        trafficLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, navigating else { return }
                let now = Date().timeIntervalSince1970
                if let r = route, let p = progress { trafficGate.note(along_m: max(r.distance_m - p.remaining_m, 0), now: now) }
                // While the route is active, until the car has been still for 10 minutes (a jam is when traffic matters): then nothing is asked for and the data runs out at its max-age (NAV-23b).
                if trafficRR.due(now: now), trafficGate.moving(now: now) { await trafficTick() }
            }
        }
    }

    /// NAV-23b: an active route whose car has not been still for 10 minutes. The map layer treats it as moving too.
    var trafficActive: Bool { navigating && trafficGate.moving(now: Date().timeIntervalSince1970) }

    func routeHeading(_ r: Route, along: Double) -> Double? {
        let c = r.geometry.coordinates
        var s = 0.0
        for i in 1..<max(c.count, 1) {
            let cl = cos(c[i][1] * .pi / 180), d = hypot((c[i][1] - c[i - 1][1]) * 110_574, (c[i][0] - c[i - 1][0]) * 111_320 * cl)
            if s + d >= along { return (atan2((c[i][0] - c[i - 1][0]) * cl, c[i][1] - c[i - 1][1]) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
            s += d
        }
        return nil
    }

    func trafficTick() async {
        guard navigating, !rerouting, !busy, let r = route, let d = destination, let p = progress, let eng = engine,
              let key = TrafficFeed.activeKey, let from = here else { return }
        let now = Date().timeIntervalSince1970, mine = seq
        let along = max(r.distance_m - p.remaining_m, 0)
        let before = await TrafficFeed.live.requests
        guard let got = await TrafficFeed.live.overlay(for: r, engine: eng, key: key, from_m: along) else {
            trafficRR.missed(now: now, tiles: await TrafficFeed.live.requests - before)  // typical speeds; nothing decided (the data in hand runs out at its max-age)
            return
        }
        trafficRR.record(now: now, tiles: await TrafficFeed.live.requests - before)
        guard navigating, mine == seq, engine === eng, !rerouting else { return }
        traffic = (got.overlay, now - got.overlay.age_s); trafficExpires = got.expires
        NSLog("TRAFFIC_DATA %d tiles, valid for %.0f s, delay %.0f s", got.tiles, got.expires - now, got.overlay.edges.isEmpty ? 0 : (route?.traffic?.delay_s ?? 0))
        TrafficMapDriver.shared.routeTilesRefreshed()  // NAV-23: the map layer redraws from these tiles, no request
        let passed = StopNumbering.passed(route: r, step: p.step), via = remainingStops(passed: passed)
        var req = service.request(from, d, vehicle: vehicle.request, options: avoid.request, heading: routeHeading(r, along: along), via: via)
        req.traffic = currentTraffic
        let asked = req
        guard let old = await Task.detached(priority: .utility, operation: { eng.remaining(of: r, from: along, request: asked) }).value else { return }
        let resp = await routeOnCurrent(from, d, heading: req.start_heading_deg, via: via, traffic: currentTraffic, cancel: RouteService.Cancel())
        guard navigating, mine == seq, !rerouting, let new = resp?.route else { return }
        let decision = trafficRR.decide(now: now, old: old, new: new, newClosed: new.traffic?.closed_edges ?? 0)
        NSLog("TRAFFIC_CHECK along %.0f m: old %.0f s (delay %.0f s, %d closed ahead), new %.0f s, %@ · %.0f tiles/h", along, old.duration_s, old.delay_s, old.closedAhead,
              new.duration_s, "\(decision)", trafficRR.tilesPerHour())
        guard case .reroute = decision else {  // stay: the arrival time follows the delay still ahead on this route
            var rt = r
            rt.traffic = RouteTraffic(delay_s: old.delay_s, typical_s: old.typical_s, profile: [[0, 0], [along, 0], [max(r.distance_m, along + 1), old.delay_s]],
                                      covered_m: old.covered_m, closed_edges: old.closedAhead, age_s: got.overlay.age_s, source: got.overlay.source)
            estimator.traffic = old.delay_s > 0 ? TrafficDelay(route: rt, requestedAt: now, expiresAt: got.expires)?.hook() : nil
            return
        }
        seq += 1
        StopNumbering.commit(passed: passed, stops: &stops, reached: &stopsReached)
        setRoute(new)
        if cellEngine != nil { CorridorPrefetcher.shared.start(along: line) }
        estimator.reset()
        offRoute.reset(anchor: GeoPoint(from))
        if let t = decision.prompt { trafficNote = t; voice.readBack(t) }
        print("TRAFFIC_REROUTE", decision)
    }
}
