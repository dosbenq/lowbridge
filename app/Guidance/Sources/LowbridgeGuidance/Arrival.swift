import Foundation

/// Arrival and parking (NAV-24, US-27). Pure logic on plain values, so `swift test` covers it: which side of the street the
/// destination is on, the parking near it, the trip summary and the "park here" memory.

public enum StreetSide: String, Equatable, Sendable {
    case left, right
    public var word: String { rawValue }
}

public enum ArrivalSide {
    /// What the geometry says about the destination: how far it lies to the left of the direction of travel at the end of the route
    /// (negative: to the right) and how far ahead (negative: behind), in metres, and the side when it can honestly be given.
    public struct Reading: Equatable {
        public var side: StreetSide?
        public var lateral_m: Double
        public var along_m: Double
    }

    /// Nearer than this to the centre line, the destination is on the road itself (the engine snaps a pin to the road): no side.
    public static let minLateral_m = 6.0
    /// The last stretch of the route that gives the direction of travel.
    public static let approach_m = 15.0
    /// A destination farther than this from where the route ends was not snapped to this road: no side.
    public static let maxOffset_m = 120.0

    /// `route`: the route's line, last point last. `destination`: the point asked for (the pin, a place). The route ends at the
    /// road point nearest to it. The side is nil when the offset is small (on the road), when the destination lies mostly ahead of
    /// or behind the end of the route rather than beside it (lateral less than half the distance along), when it is far from the road,
    /// or when the route's end has no direction (fewer than two distinct points).
    public static func side(route: [GeoPoint], destination: GeoPoint) -> Reading? {
        guard let end = route.last else { return nil }
        // the direction of travel: from the last point at least `approach_m` back (or the first, on a short route) to the end
        var from: GeoPoint?
        for p in route.dropLast().reversed() {
            from = p
            if RouteTracker.meters(p, end) >= approach_m { break }
        }
        guard let a = from, RouteTracker.meters(a, end) >= 1 else { return nil }
        let k = cos(end.latitude * .pi / 180) * 111_195
        let hx = (end.longitude - a.longitude) * k, hy = (end.latitude - a.latitude) * 111_195
        let hl = hypot(hx, hy)
        let (ux, uy) = (hx / hl, hy / hl)  // unit direction, east and north
        let vx = (destination.longitude - end.longitude) * k, vy = (destination.latitude - end.latitude) * 111_195
        let along = vx * ux + vy * uy
        let left = -uy * vx + ux * vy  // the left-hand normal of the direction of travel
        var r = Reading(side: nil, lateral_m: left, along_m: along)
        guard hypot(vx, vy) <= maxOffset_m, abs(left) >= minLateral_m, abs(left) >= 0.5 * abs(along) else { return r }
        r.side = left > 0 ? .left : .right
        return r
    }

    /// The sentence for the card and the voice: "Your destination is on the right".
    public static func sentence(_ side: StreetSide) -> String { "Your destination is on the \(side.word)" }

    /// What the voice says at the arrival maneuver: the engine's own instruction, then the side when it is known.
    public static func spoken(instruction: String, side: StreetSide?) -> String {
        guard let side else { return instruction }
        return instruction + ". " + sentence(side)
    }
}

/// When the arrival counts (NAV-24b). `GuidanceProgress.arrived` alone is one fix snapped within 20 m of the end, and a latch stops rerouting,
/// so one bad fix (a multipath jump, a dead-reckoned estimate, accuracy 40 m) must not set it. A fix whose accuracy is `good_m` or better
/// latches at once: 25 m is the 20 m arrival radius plus a little, tighter than the 65 m the position keeper still uses. A less accurate fix
/// (up to `usable_m`, the keeper's limit) latches only as the second `arrived` fix in a row. An invalid accuracy (negative) or worse than `usable_m` never counts.
public struct ArrivalLatch: Equatable, Sendable {
    public static let good_m = 25.0, usable_m = 65.0, streakNeeded = 2
    private var streak = 0
    public init() {}

    /// Once per fix: whether this fix latches the arrival.
    public mutating func latches(arrived: Bool, accuracy_m: Double) -> Bool {
        guard arrived, accuracy_m >= 0, accuracy_m <= Self.usable_m else { streak = 0; return false }
        if accuracy_m <= Self.good_m { streak = 0; return true }
        streak += 1
        return streak >= Self.streakNeeded
    }
    public mutating func reset() { streak = 0 }

    /// The accuracy the latch is fed for a fix: a position that is only estimated (dead reckoning, `approximate`) is not a fix, so it gets -1 and never counts.
    public static func accuracy(approximate: Bool, horizontalAccuracy: Double) -> Double { approximate ? -1 : horizontalAccuracy }
}

/// Waits for the car to stop before the arrival card takes over: `ArrivalLatch` says the end is reached, this says the drive is over.
/// A car that goes on past the end, or keeps creeping there, is let go after `passed_m` or `longest_s`, so guidance never chases it round.
public struct ArrivalStop: Sendable {
    public static let stopped_mps = 2.5, passed_m = 30.0, longest_s = 20.0
    private var reached: (route: Int, closest_m: Double, at: Date)?
    public init() {}

    /// Once per fix. `atEnd`: the latch counts this fix as arrived. `usable`: a real fix, not an estimate. `speed_mps` below zero: unknown.
    public mutating func latches(route: Int, atEnd: Bool, usable: Bool, speed_mps: Double, fromEnd_m: Double, at: Date) -> Bool {
        if reached?.route != route { reached = nil }
        if reached == nil {
            guard atEnd else { return false }
            reached = (route, fromEnd_m, at)
        }
        guard usable, var r = reached else { return false }
        r.closest_m = min(r.closest_m, fromEnd_m)
        reached = r
        return speed_mps <= Self.stopped_mps || fromEnd_m - r.closest_m >= Self.passed_m || at.timeIntervalSince(r.at) >= Self.longest_s
    }
    public mutating func reset() { reached = nil }

}

// MARK: parking

public struct ParkingCandidate: Equatable, Sendable {
    public var id: Int
    public var name: String
    public var location: GeoPoint
    public var note: String   // "Paid", or "" when the map says nothing
    public var what: String   // what it is called when it has no name: "Parking", or "Parking deck" where the map says so
    public init(id: Int, name: String, location: GeoPoint, note: String = "", what: String = ParkingRanker.unnamed) {
        self.id = id; self.name = name; self.location = location; self.note = note; self.what = what
    }
}

public struct ParkingOption: Equatable, Sendable, Identifiable {
    public var id: Int
    public var name: String            // `what` it is when the data has no name
    public var location: GeoPoint
    public var distance_m: Double      // straight line to the destination
    public var note: String = ""
    public var unnamed = false
    public var side = ""               // "north": which way from the destination, when the name alone would not tell two apart

    /// "300 ft away", or "300 ft north".
    public var distanceText: String { "\(ParkingRanker.label(distance_m)) \(side.isEmpty ? "away" : side)" }
}

/// What the card can say about parking: three different truths, never mixed up.
public enum ParkingResult: Equatable, Sendable {
    case searching
    case options([ParkingOption])
    case noneNearby(radius_m: Double)  // the data covers here and has no parking within range
    case noData                        // no place data on the phone for here, or the search failed: nothing is claimed
}

public enum ParkingRanker {
    public static let walkRange_m = 600.0
    public static let limit = 3
    /// Two entries with the same name (or both unnamed) within this distance of each other are one lot mapped twice (an area and its entrance).
    public static let duplicate_m = 40.0
    /// The search data's name for a car park the map has none for.
    public static let unnamed = "Parking"

    /// The candidates within `maxDistance_m` of the destination, nearest first, duplicates dropped, at most `limit`.
    public static func rank(_ candidates: [ParkingCandidate], near destination: GeoPoint, maxDistance_m: Double = walkRange_m, limit: Int = limit) -> [ParkingOption] {
        let all = candidates.map { c in
            let name = c.name.trimmingCharacters(in: .whitespaces)
            let none = name.isEmpty || name == unnamed
            return ParkingOption(id: c.id, name: none ? c.what : name, location: c.location,
                                 distance_m: RouteTracker.meters(c.location, destination), note: c.note, unnamed: none)
        }
        .filter { $0.distance_m <= maxDistance_m }
        .sorted { ($0.distance_m, $0.id) < ($1.distance_m, $1.id) }
        var kept: [ParkingOption] = []
        for o in all {
            guard let i = kept.firstIndex(where: { ($0.unnamed && o.unnamed || $0.name == o.name) && RouteTracker.meters($0.location, o.location) < duplicate_m })
            else { kept.append(o); continue }
            // an entrance says nothing about what it leads into: keep what the other copy knows
            if kept[i].unnamed && kept[i].name == unnamed { kept[i].name = o.name }
            if kept[i].note.isEmpty { kept[i].note = o.note }
        }
        return Array(kept.prefix(limit))
    }

    /// Car parks with no name, told apart by the street each is by (`streets`, in the same order, "" for none) and, where two
    /// would still read the same, by which way they are from the destination. Named ones are left as the map has them.
    public static func described(_ options: [ParkingOption], byStreet streets: [String], from destination: GeoPoint) -> [ParkingOption] {
        var out = options
        for i in out.indices where out[i].unnamed && i < streets.count && !streets[i].isEmpty { out[i].name += " by \(streets[i])" }
        let count = Dictionary(out.map { ($0.name, 1) }, uniquingKeysWith: +)
        for i in out.indices where out[i].unnamed && count[out[i].name, default: 0] > 1 { out[i].side = compass(from: destination, to: out[i].location) }
        return out
    }

    static func compass(from a: GeoPoint, to b: GeoPoint) -> String {
        let east = (b.longitude - a.longitude) * cos(a.latitude * .pi / 180), north = b.latitude - a.latitude
        let turn = atan2(east, north) / (2 * .pi)  // 0 is north, a quarter is east
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        return names[(Int((turn * 8).rounded()) + 8) % 8]
    }

    /// `hasData`: the search ran against place data for this area (a complete answer, or any result). An empty answer without it claims nothing.
    public static func result(_ candidates: [ParkingCandidate], near destination: GeoPoint, hasData: Bool) -> ParkingResult {
        let o = rank(candidates, near: destination)
        if !o.isEmpty { return .options(o) }
        return hasData ? .noneNearby(radius_m: walkRange_m) : .noData
    }

    /// "120 m" / "300 ft": short distances for the list (feet, as the rest of the app on a US phone).
    public static func label(_ m: Double, metric: Bool = false) -> String {
        if metric { return m < 1000 ? "\(Int((m / 10).rounded()) * 10) m" : String(format: "%.1f km", m / 1000) }
        let ft = m * 3.28084
        return ft < 1000 ? "\(Int((ft / 10).rounded()) * 10) ft" : String(format: "%.1f mi", m / 1609.344)
    }
}

// MARK: trip summary

/// Distance driven and time taken, summed from the fixes (so a reroute or a detour counts what was driven, not what was planned).
public struct TripOdometer {
    public private(set) var distance_m = 0.0
    public private(set) var startedAt: Date?
    private var last: (p: GeoPoint, at: Date)?
    /// A hop shorter than this is jitter of a standing car; one implying more than `maxSpeed_mps` is a jump, not driving.
    public static let minHop_m = 3.0, maxSpeed_mps = 70.0, worstAccuracy_m = 50.0

    public init() {}

    public var isRunning: Bool { startedAt != nil }
    public mutating func begin(at: Date) { self = TripOdometer(); startedAt = at }
    public mutating func reset() { self = TripOdometer() }

    public mutating func add(_ p: GeoPoint, accuracy_m: Double, at: Date) {
        guard startedAt != nil, accuracy_m >= 0, accuracy_m <= Self.worstAccuracy_m else { return }
        guard let l = last else { last = (p, at); return }
        let hop = RouteTracker.meters(l.p, p), dt = at.timeIntervalSince(l.at)
        guard hop >= Self.minHop_m else { return }  // the anchor stays, so slow creeping still adds up
        last = (p, at)
        if dt > 0, hop / dt <= Self.maxSpeed_mps { distance_m += hop }
    }

    public func summary(arrivedAt: Date) -> TripSummary? {
        guard let s = startedAt else { return nil }
        return TripSummary(distance_m: distance_m, duration_s: max(arrivedAt.timeIntervalSince(s), 0), arrivedAt: arrivedAt)
    }
}

public struct TripSummary: Equatable, Sendable {
    public var distance_m: Double, duration_s: Double
    public var arrivedAt: Date
}

// MARK: park here

/// Where the car was left (US-27): the position of the phone when the driver tapped "Park here", kept on this device only.
public struct ParkedSpot: Codable, Equatable, Sendable {
    public var latitude: Double, longitude: Double
    public var savedAt: Date
    public var note: String   // where it was parked: the destination's name, or empty
    public var point: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }
    public init(point: GeoPoint, savedAt: Date, note: String) { latitude = point.latitude; longitude = point.longitude; self.savedAt = savedAt; self.note = note }

    /// "Parked 12 min ago", "Parked 3 h ago", "Parked yesterday".
    public func age(now: Date) -> String {
        let s = max(now.timeIntervalSince(savedAt), 0)
        if s < 90 { return "Parked just now" }
        if s < 3600 { return "Parked \(Int((s / 60).rounded())) min ago" }
        if s < 86_400 { return "Parked \(Int((s / 3600).rounded())) h ago" }
        let d = Int(s / 86_400)
        return d == 1 ? "Parked yesterday" : "Parked \(d) days ago"
    }
}

/// One spot, kept in a file of its own (like the saved places: left out of iCloud and computer backups, never sent anywhere).
public struct ParkedSpotStore {
    public let url: URL
    public init(url: URL) { self.url = url }
    /// `Application Support/parked-car.json`.
    public static var standard: ParkedSpotStore { ParkedSpotStore(url: ((try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory).appending(path: "parked-car.json")) }

    public func load() -> ParkedSpot? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ParkedSpot.self, from: $0) } }

    /// The flag is set after every write: an atomic write replaces the file, and a new file starts without it.
    @discardableResult public func save(_ s: ParkedSpot) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? JSONEncoder().encode(s).write(to: url, options: .atomic)) != nil else { return false }
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        var u = url; try? u.setResourceValues(v)
        return true
    }
    public func clear() { try? FileManager.default.removeItem(at: url) }
}
