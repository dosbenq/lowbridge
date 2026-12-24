import Foundation
import LowbridgeEngine

/// NAV-14 (US-28): the active trip survives a kill, a crash, a call or a memory eviction. Pure values and file I/O with no
/// UIKit or CoreLocation, so `swift test` covers them; the app's `TripResume` decides when to save and shows the offer.

/// A stop on a saved trip.
public struct SavedStop: Codable, Equatable {
    public var lat: Double, lon: Double, name: String
    public init(lat: Double, lon: Double, name: String) { self.lat = lat; self.lon = lon; self.name = name }
}

/// What it takes to put the trip back: the route as driven (so it is the same route, not a new calculation), the destination,
/// the stops still ahead and how many were already reached (spoken numbers stay the trip's own).
public struct SavedTrip: Codable {
    public static let currentVersion = 1
    public var version = SavedTrip.currentVersion
    public var savedAt: Double                 // seconds since 1970
    public var destLat: Double, destLon: Double
    public var destinationName: String?
    public var stops: [SavedStop]
    public var stopsReached: Int
    /// Stops at the front of `stops` already arrived at but not yet dropped (no new route since). A recalculation on resume drops
    /// them; the restored route still has them. Nil in files saved before this was kept.
    public var stopsPassed: Int?
    /// The route's edge ids belong to the joined graph cells it was planned on, which are not loaded after a relaunch:
    /// such a trip is calculated again from the current position instead of restored.
    public var usesCellGraph: Bool
    public var route: Route
    public init(savedAt: Double, destLat: Double, destLon: Double, destinationName: String?, stops: [SavedStop], stopsReached: Int,
                usesCellGraph: Bool, route: Route, stopsPassed: Int? = nil) {
        self.savedAt = savedAt; self.destLat = destLat; self.destLon = destLon; self.destinationName = destinationName
        self.stops = stops; self.stopsReached = stopsReached; self.usesCellGraph = usesCellGraph; self.route = route
        self.stopsPassed = stopsPassed
    }
}

/// The last position seen while guiding: a small file, rewritten every few seconds (the route file only when the route changes).
public struct SavedPosition: Codable, Equatable {
    public var lat: Double, lon: Double, at: Double, remaining_m: Double
    public init(lat: Double, lon: Double, at: Double, remaining_m: Double) { self.lat = lat; self.lon = lon; self.at = at; self.remaining_m = remaining_m }
}

public enum ResumeDecision: Equatable {
    /// Offer "Resume navigation"; `restoreRoute` false means calculate again (the car is far from the saved line, or the route is a cell route).
    case offer(restoreRoute: Bool)
    case discard(Reason)
    public enum Reason: String, Equatable { case noTrip, wrongVersion, tooOld, arrived }
}

public enum ResumePolicy {
    /// A trip whose last fix is older than this is a different outing: it is dropped, not offered. Two hours covers a long stop
    /// (fuel, a meal, a phone call that ran long) and a restart; a trip left overnight is not "resumed".
    public static let maxAge_s = 2 * 3600.0
    /// Within this distance of the saved line the saved route is restored as it was; farther, it is calculated again.
    public static let onRoute_m = 500.0
    /// Fewer than this remaining counts as arrived.
    public static let arrived_m = 40.0

    public static func decide(trip: SavedTrip?, position: SavedPosition?, now: Double, here: GeoPoint?, regionGraphReady: Bool) -> ResumeDecision {
        guard let trip else { return .discard(.noTrip) }
        guard trip.version == SavedTrip.currentVersion else { return .discard(.wrongVersion) }
        let last = position?.at ?? trip.savedAt
        guard now - last <= maxAge_s, now >= last - 60 else { return .discard(.tooOld) }
        if let p = position, p.remaining_m < arrived_m { return .discard(.arrived) }
        guard !trip.usesCellGraph, regionGraphReady, trip.route.edge_ids != nil else { return .offer(restoreRoute: false) }
        guard let here else { return .offer(restoreRoute: true) }  // no fix yet: the tracker places the car when one arrives
        return .offer(restoreRoute: distanceToLine(here, trip.route.geometry.coordinates) <= onRoute_m)
    }

    /// Meters from `p` to the nearest point of `line` (lon, lat pairs).
    public static func distanceToLine(_ p: GeoPoint, _ line: [[Double]]) -> Double {
        guard line.count > 1 else { return line.first.map { RouteTracker.meters(p, GeoPoint(latitude: $0[1], longitude: $0[0])) } ?? .infinity }
        let k = cos(p.latitude * .pi / 180), m = 111_320.0
        var best = Double.infinity
        for i in 1..<line.count {
            let ax = (line[i - 1][0] - p.longitude) * k * m, ay = (line[i - 1][1] - p.latitude) * m
            let bx = (line[i][0] - p.longitude) * k * m, by = (line[i][1] - p.latitude) * m
            let dx = bx - ax, dy = by - ay, len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len2)) : 0
            best = min(best, hypot(ax + t * dx, ay + t * dy))
        }
        return best
    }
}

/// Decides when the small position file is rewritten: at most every `interval_s`, and at once when forced.
public struct SaveThrottle: Equatable {
    public var interval_s: Double
    private var last = -Double.infinity
    public init(interval_s: Double = 5) { self.interval_s = interval_s }
    public mutating func due(now: Double, force: Bool = false) -> Bool {
        guard force || now - last >= interval_s else { return false }
        last = now
        return true
    }
}

/// The two files in a folder (Application Support in the app). Writes are atomic: a kill during a write leaves the old file.
public struct TripFiles {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }
    private var tripURL: URL { folder.appendingPathComponent("active-trip.json") }
    private var positionURL: URL { folder.appendingPathComponent("active-trip-position.json") }

    public func save(_ t: SavedTrip) throws { try write(t, to: tripURL) }
    public func save(_ p: SavedPosition) throws { try write(p, to: positionURL) }
    public func loadTrip() -> SavedTrip? { read(tripURL) }
    public func loadPosition() -> SavedPosition? { read(positionURL) }
    public func clear() {
        for u in [tripURL, positionURL] { try? FileManager.default.removeItem(at: u) }
    }
    private func write<T: Encodable>(_ v: T, to url: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(v).write(to: url, options: .atomic)
    }
    private func read<T: Decodable>(_ url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
}
