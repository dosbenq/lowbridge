import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeRegions
import Observation
import QuartzCore
import UIKit

/// Free drive (LB-046): the horizon without a route, and the speed badge. Split out of Routing.swift (NAV-16); no behaviour change.
extension RouteModel {
    /// The speed comes from the fix alone; the limit from the horizon, when there is a road graph under the car (`g`).
    /// A dead-reckoned estimate carries the last speed, which is not a measurement: it is not shown.
    func publishBadge(_ loc: CLLocation, graph g: Graph?, ahead window: AheadGuidance? = nil) {
        let l = g == nil ? nil : (window ?? ahead)?.state.speedLimit, country = g?.metadata["country"] as? String ?? self.country
        let b = SpeedBadge.make(value: l?.value, unit: l?.unit, conditional: l?.conditional ?? false, country: country,
                                speed_mps: positioning.approximate ? nil : loc.speed, margin: SpeedBadge.margin, inferred: l?.inferred ?? false)
        if b != speedBadge { speedBadge = b }  // published on change only: no redraw for a fix that shows the same
    }

    // MARK: free drive (LB-046)

    /// Free drive is "no route driven": it starts by itself when the car holds speed (`FreeDriveTrigger`), or by the button, and
    /// gives way to a route the moment one starts. Foreground only, like every fix the app gets.
    /// Not navigating: decide whether free drive is on, and while it is, match the fix to a road (no route to follow),
    /// run the horizon on it with no route, and show the limit, the nearest warning or curve and say it once.
    func freeDriveFix(_ loc: CLLocation) {
        guard !WalkSession.shared.walking else { return }  // a jumpy fix on foot is not a car
        let t0 = CACurrentMediaTime()
        defer { if freeDrive { logFreeCost((CACurrentMediaTime() - t0) * 1000) } }
        let now = Date.now.timeIntervalSinceReferenceDate, speed = loc.speed >= 0 ? loc.speed : location.derivedSpeed(loc, now: now)
        if FreeDriveSettings.auto || freeDrive { freeTrigger.update(speed_mps: speed, now: now, routeActive: false) }
        if freeTrigger.active != freeDrive { freeTrigger.active ? beginFreeDrive() : endFreeDrive(routeStarted: false) }
        guard freeDrive else { return }
        let gps = GPSFix(loc)
        guard let src = freeSource(gps) else { publishBadge(loc, graph: nil); return }  // no road data: the speed alone
        let g = src.graph, road = src.road, a = src.ahead
        if !positioning.approximate, let r = road { positioning.lastRoad = (r, src.matcher) }
        a.update(route: nil, routeID: Self.freeRouteID, vehicle: vehicle.request, fix: gps, road: road,
                 history: src.matcher === matcher ? DrivingHistoryStore.shared.history : nil)  // the learned turns are keyed to the region graph
        publishBadge(loc, graph: g, ahead: a)  // NAV-17: the window's own horizon when the cells answer
        let country = g.metadata["country"] as? String ?? "US", v = speed ?? -1
        let reports = ReportStore.shared.reports(country: country), here = GeoPoint(loc.coordinate), course = loc.course >= 0 ? loc.course : nil
        let sel = FreeDriveAlerts.selection(a.state, speed_mps: v, vehicle: vehicle.request,
                                            cameras: SpeedCameraAlerts.enabled(country: country, setting: RoadWarningSettings.cameraSetting),
                                            reports: reports, here: here, course: course, listed: CameraList.bundled)
        let alert = sel.chip.map { FreeDriveAlert(warning: $0, distance_m: ($0.at_m / 5).rounded() * 5) }
        let all = FreeDriveAlerts.warnings(a.state, speed_mps: v >= 0 ? v : a.state.speedLimit?.limit_mps ?? 0, vehicle: vehicle.request,
                                           cameras: SpeedCameraAlerts.enabled(country: country, setting: RoadWarningSettings.cameraSetting),
                                           reports: reports, here: here, course: course, listed: CameraList.bundled)
        let signs = MapSigns.visible(all, traveled_m: 0, laneStage: false)  // LB-099
        if signs.map(\.id) != freeSigns.map(\.id) { freeSigns = signs }
        freeSignal = MapSigns.nextSignal(all, traveled_m: 0, laneStage: false, chip: sel.chip).map { ($0.warning, ($0.distance_m / 5).rounded() * 5) }
        if alert != freeAlert { freeAlert = alert }  // the distance moves in steps of 5 m: a fix that shows the same draws nothing
        voice.announceFree(sel, speed_mps: v >= 0 ? v : a.state.speedLimit?.limit_mps ?? 0, measured_mps: v >= 0 ? v : nil, enabled: RoadWarningSettings.spoken, metric: !RoadWarningSettings.imperial(country))
        BreakReminder.shared.freeDrive(self, warnings: sel, speed_mps: max(v, 0))
    }

    /// NAV-17: the matcher under the car in free drive: the region graph's while it has a road for the fix, else the cell window's
    /// (no region installed, or the car is past its edge: a few fixes in a row with no road, so a car park does not fetch cells).
    func freeSource(_ gps: GPSFix) -> CellFreeDrive.Source? {
        if let matcher {
            // After a route, `matcher` is still that route's joined roads, which on a long trip hold only main roads away from it:
            // there a road well off the fix is a miss, or the side street under the car is never looked for.
            let road = matcher.update(gps).flatMap { cellEngine == nil || $0.distance_m <= MatchedRouteTracker.trust_m(accuracy_m: 0) ? $0 : nil }
            regionMisses = road == nil ? regionMisses + 1 : 0
            if road != nil || regionMisses < 3 || !CellDirections.enabled {
                let a = ahead ?? AheadGuidance(graph: matcher.graph)
                ahead = a
                return .init(graph: matcher.graph, road: road, ahead: a, matcher: matcher)
            }
        }
        guard CellDirections.enabled else { return nil }
        return cellFree.fix(gps, vehicle: vehicle.request)
    }

    /// The approximate-position state changed (dead reckoning began or ended).
    func positionChanged() {
        approximatePosition = positioning.approximate ? positioning.estimate : nil
        if positioning.approximate { speedBadge = speedBadge?.withoutSpeed() }  // even where there is nothing to estimate along
    }

    /// Main-thread cost of one free-drive fix (match, horizon, chip, voice), logged every 30 fixes: `FREE_DRIVE_COST`.
    func logFreeCost(_ ms: Double) {
        freeCost.n += 1; freeCost.sum += ms; freeCost.max = max(freeCost.max, ms)
        if freeCost.n == 30 {
            NSLog("FREE_DRIVE_COST 30 fixes avg %.2f ms max %.2f ms", freeCost.sum / 30, freeCost.max)
            freeCost = (0, 0, 0)
        }
    }

    /// The button: start free drive now, or end it (a car moving on does not start it again until it has stopped once).
    func toggleFreeDrive() {
        guard !navigating else { return }
        if freeDrive { freeTrigger.end(); endFreeDrive(routeStarted: false) }
        else { freeTrigger.start(now: Date.now.timeIntervalSinceReferenceDate); beginFreeDrive() }
    }

    func beginFreeDrive() {
        freeDrive = true; NavBackground.shared.sync(navigating: false, freeDrive: true)
        UIApplication.shared.isIdleTimerDisabled = true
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
    func endFreeDrive(routeStarted: Bool) {
        guard freeDrive else { return }
        freeTimer?.cancel(); freeTimer = nil
        UIApplication.shared.isIdleTimerDisabled = navigating
        freeDrive = false; NavBackground.shared.sync(navigating: navigating, freeDrive: false); freeAlert = nil; freeSigns = []; freeSignal = nil; speedBadge = nil
        cellFree.release()  // NAV-17: the cell window's memory goes with free drive
        if !navigating { positioning.stop() }
        if !routeStarted { voice.endFree() }
        NSLog("FREE_DRIVE off (%@)", routeStarted ? "route started" : "stopped")
    }
}
