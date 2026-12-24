import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeRegions
import LowbridgeWalk
import Observation

/// Walking tiles on the phone: the published set in our bucket (`walk/<version>/walk.pmtiles`), read by range like the map and the
/// graph cells, and kept on the phone. `-walkbase <url>` points at another host, `-walkversion <v>` at another set, and
/// `-walkTiles <folder>` reads `<folder>/<x>/<y>.walk` files instead (tests, and a build not yet published).
final class AppWalkTiles: WalkTileSource, @unchecked Sendable {
    static let defaultVersion = "us-20261224-v1"
    static let shared = AppWalkTiles()

    private let version = UserDefaults.standard.string(forKey: "walkversion") ?? AppWalkTiles.defaultVersion
    private let folder = UserDefaults.standard.string(forKey: "walkTiles").map { FolderTileSource(root: URL(fileURLWithPath: $0)) }
    private let cache = TileDiskCache(directory: URL.cachesDirectory.appending(path: "walkcache", directoryHint: .isDirectory), limitBytes: 100 << 20)
    private let reader: PMTilesReader

    private init() {
        let base = UserDefaults.standard.string(forKey: "walkbase").flatMap { URL(string: $0) } ?? TileSource.baseURL
        reader = PMTilesReader(source: HTTPByteSource(url: base.appending(path: "walk/\(version)/walk.pmtiles"), version: "walk/\(version)"),
                               directoryCache: cache, cachePrefix: "walk/\(version)")
    }

    func tile(_ id: LowbridgeWalk.TileID) async throws -> Data? {
        if let folder { return try await folder.tile(id) }
        let key = "walk/\(version)/\(id.x)/\(id.y)"
        let stored: Data
        if let d = cache.get(key) { stored = d } else {
            guard let d = try await reader.tile(z: WalkTile.zoom, x: id.x, y: id.y) else { return nil }
            cache.put(key, d)
            stored = d
        }
        return try CellStore.defaultDecode(stored)
    }
}

extension AppWalkTiles {
    /// Whether there is walking data where `c` is: the published set answers for that tile (or it is kept on the phone, or
    /// `-walkTiles` has it). Walking is offered on Home only then, so nothing is offered that cannot load.
    func covers(_ c: CLLocationCoordinate2D) async -> Bool {
        let tile = WalkTile.tile(of: WalkPoint(lat: c.latitude, lon: c.longitude))
        return ((try? await self.tile(tile)) ?? nil) != nil
    }
}

/// One walk: asked for, shown, walked. The engine is `LowbridgeWalk`; this is the state the views read.
@MainActor @Observable
final class WalkSession {
    static let shared = WalkSession()

    enum Phase: Equatable {
        case idle
        case planning
        case preview(WalkRoute)
        case walking(WalkRoute, WalkTracker.Progress?)
        case arrived(WalkRoute)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    private(set) var destination: CLLocationCoordinate2D?
    private(set) var name = "Destination"
    private(set) var rerouting = false
    /// Bumped when the line on the map changes.
    private(set) var version = 0

    @ObservationIgnored private var tracker: WalkTracker?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var spoken = -1
    @ObservationIgnored private var lastReroute = Date.distantPast
    private var model: RouteModel { RouteModel.shared }
    private let router = WalkRouter(source: AppWalkTiles.shared)

    var active: Bool { phase != .idle }
    var walking: Bool { if case .walking = phase { return true }; return false }

    var route: WalkRoute? {
        switch phase {
        case .preview(let r), .walking(let r, _), .arrived(let r): r
        default: nil
        }
    }

    var line: [CLLocationCoordinate2D] { route?.coordinates.map { .init(latitude: $0.lat, longitude: $0.lon) } ?? [] }

    /// A walk to `c` from the chosen start, else from where the phone is. `fromHere` leaves a chosen start out: the walk from the car.
    func plan(to c: CLLocationCoordinate2D, name: String?, fromHere: Bool = false) {
        guard !model.navigating else { return }  // never while driving
        let from = fromHere ? model.here : model.start ?? model.here
        model.reset()  // a driving route and its pins give way to the walk
        PlacePick.shared.clear()
        PlaceResults.shared.close()
        destination = c
        self.name = name ?? "Destination"
        compute(from: from, to: c)
    }

    private func compute(from: CLLocationCoordinate2D?, to c: CLLocationCoordinate2D) {
        task?.cancel()
        guard let from else { return fail("Waiting for your location. Try again in a moment.") }
        phase = .planning
        version += 1
        let router = router, a = WalkPoint(lat: from.latitude, lon: from.longitude), b = WalkPoint(lat: c.latitude, lon: c.longitude)
        task = Task { [weak self] in
            do {
                let r = try await Task.detached(priority: .userInitiated) { try await router.route(from: a, to: b) }.value
                guard let self, !Task.isCancelled else { return }
                self.phase = .preview(r)
                self.version += 1
                self.fit(r)
                NSLog("WALK route %.0f m %.0f s %d steps %d notes", r.distance_m, r.duration_s, r.steps.count, r.notes.count)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.fail(Self.words(error))
            }
        }
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        version += 1
        NSLog("WALK failed %@", message)
    }

    static func words(_ e: Error) -> String {
        switch e {
        case WalkError.tooFar(let m): return "That is \(WalkRoute.distanceText(m)) away in a straight line, too far to plan a walk."
        case WalkError.noData: return "There is no walking data for here yet."
        case WalkError.nothingNear(let start): return start ? "No mapped path or street near where you are." : "No mapped path or street near that place."
        case WalkError.noRoute: return "The map has no walking way between here and there."
        default: return "Could not load walking data. Check your connection and try again."
        }
    }

    private func fit(_ r: WalkRoute) {
        model.camera = CameraCommand(id: (model.camera?.id ?? 0) + 1, coords: line)
    }

    func start() {
        guard case .preview(let r) = phase else { return }
        if model.freeDrive { model.toggleFreeDrive() }  // on foot now: no speed limit, road warnings or car marker
        tracker = WalkTracker(route: r)
        spoken = -1
        phase = .walking(r, nil)
        version += 1
        NavBackground.shared.sync(navigating: false, freeDrive: false)
        say(r.steps.first?.instruction)
    }

    func end() {
        task?.cancel()
        let was = walking
        tracker = nil
        destination = nil
        rerouting = false
        phase = .idle
        version += 1
        if was { NavBackground.shared.sync(navigating: false, freeDrive: model.freeDrive) }
    }

    /// Every fix while walking.
    func fix(_ loc: CLLocation) {
        guard case .walking(let r, _) = phase, var t = tracker, loc.horizontalAccuracy >= 0 else { return }
        let p = t.update(WalkPoint(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude), accuracy_m: loc.horizontalAccuracy)
        tracker = t
        if p.arrived {
            phase = .arrived(r)
            tracker = nil
            NavBackground.shared.sync(navigating: false, freeDrive: model.freeDrive)
            say(r.steps.last?.instruction.replacingOccurrences(of: "Arrive at", with: "You have arrived at"))
            return
        }
        phase = .walking(r, p)
        // Say each step once, a little before it: about 15 seconds of walking.
        if p.step != spoken, p.toStep_m <= 20, r.steps.indices.contains(p.step), r.steps[p.step].kind != .arrive {
            spoken = p.step
            say(r.steps[p.step].instruction)
        }
        if p.offRoute, !rerouting, Date().timeIntervalSince(lastReroute) > 10, let d = destination { reroute(from: loc.coordinate, to: d) }
    }

    private func reroute(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) {
        rerouting = true
        lastReroute = Date()
        let router = router, a = WalkPoint(lat: from.latitude, lon: from.longitude), b = WalkPoint(lat: to.latitude, lon: to.longitude)
        task = Task { [weak self] in
            let r = try? await Task.detached(priority: .userInitiated) { try await router.route(from: a, to: b) }.value
            guard let self, !Task.isCancelled, self.walking else { return }
            self.rerouting = false
            guard let r else { return }  // keep the old line; the next fix asks again
            self.tracker = WalkTracker(route: r)
            self.spoken = -1
            self.phase = .walking(r, nil)
            self.version += 1
            self.say(r.steps.first?.instruction)
        }
    }

    private func say(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        model.voice.readBack(text)  // the same mute, voice and audio rules as every prompt
    }
}
