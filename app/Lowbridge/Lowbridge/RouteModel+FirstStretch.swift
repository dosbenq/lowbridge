import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance

/// The part of a long trip that is planned first (NAV-1b): guidance for the first tens of kilometres while the rest is being planned.
struct StretchInfo: Equatable {
    /// After the stretch, from the highway network alone.
    var rest_s: Double, rest_m: Double
}

/// A coast-to-coast trip reads well over 100 MB of roads before it is planned to the end. The engine's `FirstStretch` gives the way out of town from
/// a few cells: it is shown and can be started at once, and the whole route takes its place when it is ready.
extension RouteModel {
    /// The first stretch of request `mine` is known: show it, unless the whole route is already there or the request has changed.
    func showStretch(_ f: FirstStretch, request mine: Int, began: Double) async {
        guard mine == seq, stretchWanted == mine, let r = f.response.route else { return }
        await adopt(f.engine)
        guard mine == seq, stretchWanted == mine else { return }  // the whole route came meanwhile, and adopts its own graph
        stretch = StretchInfo(rest_s: f.restSeconds, rest_m: f.restKm * 1000)
        routes = [r]; selected = 0
        setRoute(r)
        if !navigating { camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: line) }
        NSLog("CELL_STRETCH shown after %.1f s: %.0f km, %.1f MB, about %.0f min in all", Date.timeIntervalSinceReferenceDate - began, r.distance_m / 1000,
              Double(f.stats.fetchedBytes) / 1e6, (r.duration_s + f.restSeconds) / 60)
        if !navigating, UserDefaults.standard.bool(forKey: "startOnStretch") { startNavigation() }  // debug: `-startOnStretch YES` presses Start as soon as it can be
    }

    func showProgress(_ p: CellPlanProgress, request mine: Int) {
        guard mine == seq, busy, p.bytesWanted > 0 else { return }
        let mb = { (b: Int) in String(format: "%.0f", (Double(b) / 1e6).rounded(.up)) }
        let what = stretch == nil ? "Getting the roads for this trip" : "Planning the rest of the trip"
        busyNote = p.bytesRead < p.bytesWanted ? "\(what): \(mb(p.bytesRead)) of about \(mb(p.bytesWanted)) MB" : "\(what)…"
    }

    /// The whole route replaced the first stretch, perhaps on the road already: the car is somewhere along it.
    func stretchDone() {
        stretchWanted = nil
        guard stretch != nil else { return }
        stretch = nil
        guard navigating else { return }
        NSLog("CELL_STRETCH replaced while driving: the whole route is %.0f km", (route?.distance_m ?? 0) / 1000)
        tracker?.seekOnFirstFix = true
        offRoute.reset(); estimator.reset()
        CorridorPrefetcher.shared.start(along: line)
        startTrafficLoop()
    }

    /// The rest of the trip could not be planned while the driver is on the first stretch: keep guiding, and try again from where the car is.
    func retryRest() {
        let mine = seq
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, navigating, stretch != nil, mine == seq, !rerouting, let c = here else { return }
            await reroute(from: CLLocation(latitude: c.latitude, longitude: c.longitude), road: nil, since: CFAbsoluteTimeGetCurrent())
        }
    }
}
