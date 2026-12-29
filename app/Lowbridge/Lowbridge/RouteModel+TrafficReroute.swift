import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import Observation
import QuartzCore
import SwiftUI

/// A faster route the driver has not answered. Taken only on "Switch".
struct FasterRoute {
    var route: Route
    var via: String?
    var saving_s: Double
    var forkRemaining_m: Double  // guidance's distance left at the point where the two routes part
    var passed: Int              // stops already made when it was planned
    var seq: Int                 // the trip it was planned for
}

/// Reroute on live traffic and closures while driving (LB-200, NAV-2): refreshes the flow tiles ahead of the car, offers a route that saves
/// enough (or takes it, with the setting on), and takes one that avoids a closed road ahead. Policy and decision in `TrafficRerouter` (LowbridgeGuidance); this is the wiring.
extension RouteModel {
    /// `-trafficRefresh <s>` (default 180) and `-trafficMinSaving <s>` (default 120) set the policy; see TrafficRerouter.
    static var trafficConfig: TrafficRerouteConfig {
        var c = TrafficRerouteConfig(); let d = UserDefaults.standard
        if d.double(forKey: "trafficRefresh") > 0 { c.refresh_s = d.double(forKey: "trafficRefresh") }
        if d.double(forKey: "trafficMinSaving") > 0 { c.minSaving_s = d.double(forKey: "trafficMinSaving") }
        if d.double(forKey: "trafficMinRemaining") > 0 { c.minRemaining_s = d.double(forKey: "trafficMinRemaining") }
        c.automatic = d.bool(forKey: TrafficFeed.automaticKey)
        return c
    }

    /// While navigating with live traffic available (a key, or the fixture), refreshes the flow tiles ahead every `refresh_s` and
    /// offers a route that saves enough, and reroutes when a road ahead is closed. Without a key nothing is requested.
    func startTrafficLoop() {
        trafficLoop?.cancel(); trafficLoop = nil; dropFasterRoute()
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
                offerFasterRoute()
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
            if fasterRoute == nil { fasterWaiting = nil }  // not asked on old data
            return
        }
        trafficRR.record(now: now, tiles: await TrafficFeed.live.requests - before)
        trafficRR.config.automatic = UserDefaults.standard.bool(forKey: TrafficFeed.automaticKey)  // the switch counts at once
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
        let decision = trafficRR.decide(now: now, old: old, new: new, newClosed: new.traffic?.closed_edges ?? 0, accepted_s: r.usual?.extra_s ?? 0)
        NSLog("TRAFFIC_CHECK along %.0f m: old %.0f s (delay %.0f s, %d closed ahead), new %.0f s, %@ · %.0f tiles/h", along, old.duration_s, old.delay_s, old.closedAhead,
              new.duration_s, "\(decision)", trafficRR.tilesPerHour())
        guard case .reroute = decision else {  // the route stays for now: the arrival time follows the delay still ahead on it
            if case .offer(let saving) = decision, let ahead = RouteFork.ahead_m(old: r.geometry.coordinates, from_m: along, new: new.geometry.coordinates) {
                let found = FasterRoute(route: new, via: RouteFork.via(new: new, old: r.geometry.coordinates, fork_m: ahead), saving_s: saving,
                                        forkRemaining_m: p.remaining_m - ahead, passed: passed, seq: mine)
                fasterWaiting = found
                if fasterRoute == nil { fasterSpoken = false }
                else if let left = progress?.remaining_m,  // the one on screen, brought up to date
                        trafficRR.propose(saving_s: saving, forkAhead_m: left - found.forkRemaining_m, remaining_m: left, speed_mps: driveSpeed, now: now) {
                    fasterRoute = found
                }
            } else {
                dropFasterRoute()  // the saving went
            }
            var rt = r
            rt.traffic = RouteTraffic(delay_s: old.delay_s, typical_s: old.typical_s, profile: [[0, 0], [along, 0], [max(r.distance_m, along + 1), old.delay_s]],
                                      covered_m: old.covered_m, closed_edges: old.closedAhead, age_s: got.overlay.age_s, source: got.overlay.source)
            estimator.traffic = old.delay_s > 0 ? TrafficDelay(route: rt, requestedAt: now, expiresAt: got.expires)?.hook() : nil
            offerFasterRoute()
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

    // MARK: asking the driver

    /// Room on the screen and in the driver's head for a question: on the route, the next turn far off, nothing else to read.
    private var fasterRouteHasRoom: Bool {
        guard navigating, !rerouting, !arrivalSession.latched, let r = route, let p = progress, !p.arrived, p.stopArrival == nil, p.offset_m < 30,
              lanesToMove == nil, voice.player.card == nil, roadWarnings?.chip == nil,
              let next = NextTurns.of(r.maneuvers, step: p.step, toStep_m: p.toStep_m, endIsDestination: !routeIsPartial) else { return false }
        return next.toTurn_m > max(500, driveSpeed * 30)
    }

    /// Every couple of seconds while driving: ends an offer whose time is up, puts a waiting one up in a quiet stretch and says it once.
    func offerFasterRoute() {
        guard let p = progress else { return }
        let now = Date().timeIntervalSince1970
        if trafficRR.expire(now: now, remaining_m: p.remaining_m, speed_mps: driveSpeed) { dropFasterRoute(); return }  // no answer: the route stays
        guard let found = fasterWaiting else { return }
        guard fasterRouteHasRoom else {  // something more urgent: the question waits, and was not answered
            if fasterRoute != nil { trafficRR.withdraw(); fasterRoute = nil }
            return
        }
        if fasterRoute == nil {
            guard trafficRR.propose(saving_s: found.saving_s, forkAhead_m: p.remaining_m - found.forkRemaining_m, remaining_m: p.remaining_m,
                                    speed_mps: driveSpeed, now: now) else { return }
            fasterRoute = found
            NSLog("TRAFFIC_OFFER saves %.0f s, fork in %.0f m", found.saving_s, p.remaining_m - found.forkRemaining_m)
        }
        if !fasterSpoken, let t = TrafficRerouteDecision.offer(saving_s: found.saving_s).prompt { fasterSpoken = voice.ask(t) }
    }

    func dropFasterRoute() {
        trafficRR.withdraw(); fasterWaiting = nil
        if fasterRoute != nil { fasterRoute = nil }
    }

    /// "No": the route stays, and the same offer does not come back.
    func keepRoute() {
        trafficRR.keep(now: Date().timeIntervalSince1970)
        dropFasterRoute()
    }

    /// "Switch": the offered route becomes the route, if the trip is still the one it was planned for.
    func takeFasterRoute() {
        guard let f = fasterRoute else { return }
        guard navigating, f.seq == seq, !rerouting, !busy, let p = progress, p.remaining_m > f.forkRemaining_m,
              StopNumbering.passed(route: route, step: p.step) == f.passed, trafficRR.accept(now: Date().timeIntervalSince1970) else {
            dropFasterRoute()
            trafficNote = "That way is no longer open from here. Staying on this route."
            return
        }
        seq += 1
        StopNumbering.commit(passed: f.passed, stops: &stops, reached: &stopsReached)
        setRoute(f.route)
        tracker?.seekOnFirstFix = true  // it starts where the car was when it was planned, a little behind the car now
        if cellEngine != nil { CorridorPrefetcher.shared.start(along: line) }
        estimator.reset()
        if let loc = latestFix {
            progress = tracker?.update(GPSFix(loc), accuracy_m: loc.horizontalAccuracy)?.progress
            if let p = progress { arrival = estimate(p); speak(p) }
            offRoute.reset(anchor: GeoPoint(loc.coordinate))
        }
        trafficNote = "Switched to the faster route."
    }
}

/// The offer under the driving header: what is saved, where it goes, one big Switch and one No. It leaves by itself.
struct FasterRouteCard: View {
    var model: RouteModel

    var body: some View {
        if let f = model.fasterRoute {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.go.color).accessibilityHidden(true)
                    Text("\(TrafficRerouteDecision.minutes(f.saving_s)) min faster").font(Theme.Text.heading).lineLimit(1)
                    if let v = f.via { Text("via \(v)").font(Theme.Text.secondary).foregroundStyle(Theme.inkSoft.color).lineLimit(1) }
                    Spacer(minLength: 0)
                }
                HStack(spacing: Theme.Size.controlGap) {
                    Button { model.keepRoute() } label: {
                        Text("No").font(Theme.Text.cue).foregroundStyle(Theme.go.color)
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.driveButton)
                            .background(Theme.go.color.opacity(0.12), in: .capsule).contentShape(.capsule)
                    }
                    .buttonStyle(.plain).accessibilityLabel("No, keep my route").accessibilityIdentifier("faster-route-keep")
                    Button("Switch") { model.takeFasterRoute() }
                        .buttonStyle(DriveButtonStyle(wide: true)).accessibilityIdentifier("faster-route-switch")
                }
            }
            .padding(12)
            .background(Theme.panel.color, in: .rect(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("faster-route")
        }
    }
}
