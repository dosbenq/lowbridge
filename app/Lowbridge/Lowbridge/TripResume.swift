import CoreLocation
import Foundation
import LowbridgeGuidance
import Observation
import QuartzCore
import SwiftUI

/// NAV-14 (US-28): saves the active trip while guiding and offers "Resume navigation" after a kill, crash, call or eviction.
///
/// What is saved: the route as driven, the destination, the stops still ahead (`SavedTrip`, rewritten only when the route changes
/// or a stop is reached, so a reroute is saved too) and the last position (`SavedPosition`, at most every 5 s). Both are cleared when guidance ends
/// (End, arrival). Nothing leaves the phone; the files are in Application Support and are excluded from backups.
/// `ResumePolicy` (LowbridgeGuidance, unit tested) decides: a last fix older than 2 h or a trip that had arrived is dropped.
@MainActor @Observable
final class TripResume {
    static let shared = TripResume()
    enum State: Equatable { case none, offered(name: String, remaining_m: Double), resuming, failed(String) }
    private(set) var state = State.none
    /// The offer is up and unanswered (not resuming, not failed).
    var isOffering: Bool { if case .offered = state { true } else { false } }

    @ObservationIgnored private let files: TripFiles
    @ObservationIgnored private var throttle = SaveThrottle(interval_s: 5)
    @ObservationIgnored private var savedRouteID = -1
    @ObservationIgnored private var savedPassed = 0
    @ObservationIgnored private var trip: SavedTrip?
    @ObservationIgnored private let launchedAt = CACurrentMediaTime()
    @ObservationIgnored private var autoResume = false

    private init() {
        var dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        dir.append(path: "TripResume", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var rv = URLResourceValues(); rv.isExcludedFromBackup = true; try? dir.setResourceValues(rv)
        files = TripFiles(folder: dir)
    }

    private var ms: Int { Int((CACurrentMediaTime() - launchedAt) * 1000) }
    private static var now: Double { Date().timeIntervalSince1970 }

    // MARK: saving

    /// Once per fix while guiding (and when guidance starts, `loc` nil). `cells`: the route is on joined graph cells.
    func note(_ model: RouteModel, loc: CLLocation?, cells: Bool, stopsReached: Int) {
        guard model.navigating, let route = model.route, let d = model.destination else { return }
        if model.arrivalSession.latched || model.progress?.arrived == true, !model.routeIsPartial { clear(); return }
        if loc == nil && state == .resuming { return }  // no fix yet: the saved count of stops passed still stands
        let passed = model.reachedUncommitted
        if model.routeID != savedRouteID || passed != savedPassed {  // a new route (start, reroute) or a stop reached: the trip file again
            let t = SavedTrip(savedAt: Self.now, destLat: d.latitude, destLon: d.longitude, destinationName: model.destinationName,
                              stops: model.stops.map { SavedStop(lat: $0.coord.latitude, lon: $0.coord.longitude, name: $0.name) },
                              stopsReached: stopsReached, usesCellGraph: cells, route: route, stopsPassed: passed)
            do { try files.save(t); savedRouteID = model.routeID; savedPassed = passed; NSLog("TRIPRESUME saved route %d (%.0f km)", model.routeID, route.distance_m / 1000) }
            catch { NSLog("TRIPRESUME save failed: %@", error.localizedDescription) }
        }
        guard let loc, throttle.due(now: Self.now) else { return }
        try? files.save(SavedPosition(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, at: Self.now, remaining_m: model.progress?.remaining_m ?? route.distance_m))
    }

    /// Guidance ended on purpose (End, arrival): nothing to resume.
    func clear() {
        files.clear(); savedRouteID = -1; trip = nil; throttle = SaveThrottle(interval_s: 5)
        if case .offered = state { state = .none }
    }

    // MARK: offering

    /// At launch: is there a trip to offer? Cheap (two small files, one JSON route); the offer shows before the map engine is ready.
    func checkAtLaunch(_ model: RouteModel) {
        autoResume = ProcessInfo.processInfo.arguments.contains("-resumeAuto")
        let t = files.loadTrip(), pos = files.loadPosition()
        let d = ResumePolicy.decide(trip: t, position: pos, now: Self.now, here: nil, regionGraphReady: true)
        switch d {
        case .discard(let why):
            if why != .noTrip { NSLog("TRIPRESUME discard %@", why.rawValue); files.clear() }
        case .offer:
            guard let t else { return }
            trip = t
            state = .offered(name: t.destinationName ?? "your destination", remaining_m: pos?.remaining_m ?? t.route.distance_m)
            NSLog("TRIPRESUME offered at +%d ms after launch", ms)
            if autoResume { resume(model) }
        }
    }

    func dismiss() { files.clear(); trip = nil; state = .none; NSLog("TRIPRESUME dismissed") }

    /// "Resume navigation": waits for the map engine (it opens the graph in the background), then restores the saved route when the
    /// car is on it and the region graph is the one it was planned on, else calculates again from here. Starts guidance either way.
    func resume(_ model: RouteModel) {
        guard let t = trip, state != .resuming else { return }
        let tapped = ms
        state = .resuming
        Task {
            for _ in 0..<600 where model.isPreparing { try? await Task.sleep(for: .milliseconds(100)) }
            for _ in 0..<100 where model.here == nil { try? await Task.sleep(for: .milliseconds(100)) }  // tapped before the first fix
            let ready: Bool = if case .ready = model.engineState { true } else { false }
            let here = model.here.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }
            guard case .offer(let restore) = ResumePolicy.decide(trip: t, position: files.loadPosition(), now: Self.now, here: here, regionGraphReady: ready) else {
                state = .none; files.clear(); return
            }
            await model.resumeTrip(t, restoreRoute: restore && ready)
            if model.navigating {
                state = .none; savedRouteID = -1  // the next fix saves the (possibly new) route
                NSLog("TRIPRESUME navigating at +%d ms after launch (%d ms after the tap, restored=%d, route %.0f m)", ms, ms - tapped, (restore && ready) ? 1 : 0, model.route?.distance_m ?? 0)
            } else {
                state = .failed(model.error ?? "Could not restart the route. Check that the phone has a location.")
                NSLog("TRIPRESUME failed: %@", model.error ?? "no error")
            }
        }
    }
}

/// The offer at the bottom of the map: "Resume navigation to <name>".
struct ResumeOffer: View {
    var state: TripResume
    var model: RouteModel
    var body: some View {
        switch state.state {
        case .none: EmptyView()
        case .offered(let name, let remaining):
            VStack(spacing: 8) {
                Text("You were navigating to \(name)").font(.subheadline.weight(.semibold))
                Text(String(format: "%.1f mi left when the app closed", remaining / 1609.344)).font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button("Not now") { state.dismiss() }.buttonStyle(.bordered)
                    Button("Resume navigation") { state.resume(model) }.buttonStyle(.borderedProminent).accessibilityIdentifier("resume-navigation")
                }
            }
            .padding(12).background(.regularMaterial, in: .rect(cornerRadius: 14)).padding(.horizontal, 8)
        case .resuming:
            HStack { ProgressView(); Text("Resuming navigation…") }.padding(12).background(.regularMaterial, in: .capsule)
        case .failed(let why):
            VStack(spacing: 8) {
                Text(why).font(.footnote)
                HStack {
                    Button("Dismiss") { state.dismiss() }.buttonStyle(.bordered)
                    Button("Try again") { state.resume(model) }.buttonStyle(.borderedProminent).accessibilityIdentifier("resume-retry")
                }
            }
            .padding(12).background(.regularMaterial, in: .rect(cornerRadius: 14)).padding(.horizontal, 8)
        }
    }
}
