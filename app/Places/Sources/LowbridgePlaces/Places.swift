import Foundation

/// A saved destination (LB-054). Coordinates are plain numbers so the type stays Codable and free of CoreLocation.
public struct Place: Codable, Equatable, Identifiable {
    public var name: String
    public var lat: Double
    public var lon: Double
    /// Same spot, same place: coordinates rounded to about 11 m, so a re-picked search hit matches its saved copy.
    public var id: String { String(format: "%.4f,%.4f", lat, lon) }

    public init(name: String, lat: Double, lon: Double) {
        self.name = name; self.lat = lat; self.lon = lon
    }
}

/// Home, work, favourites and recent destinations (LB-054). Pure value logic, no I/O: `PlacesFile` saves it.
public struct Places: Codable, Equatable {
    public static let recentLimit = 20
    public static let displayLimit = 8
    public var home: Place?
    public var work: Place?
    public var favourites: [Place] = []
    public var recents: [Place] = []

    public init(home: Place? = nil, work: Place? = nil, favourites: [Place] = [], recents: [Place] = []) {
        self.home = home; self.work = work; self.favourites = favourites; self.recents = recents
    }

    public func isFavourite(_ p: Place) -> Bool { favourites.contains { $0.id == p.id } }

    /// Moves `p` to the front of the recents without duplicates; keeps the newest `recentLimit`.
    public mutating func addRecent(_ p: Place) {
        recents.removeAll { $0.id == p.id }
        recents.insert(p, at: 0)
        recents = Array(recents.prefix(Self.recentLimit))
    }

    public mutating func toggleFavourite(_ p: Place) {
        if isFavourite(p) { favourites.removeAll { $0.id == p.id } } else { favourites.append(p) }
    }

    /// One row of the saved-places list: the kind decides the label, icon and position. Derived from the current
    /// state every time, so a place that becomes a favourite (or Home or Work) changes row at once (#123).
    public struct Entry: Equatable, Identifiable {
        public var kind: String, icon: String, place: Place
        public var id: String { kind + place.id }
        public init(kind: String, icon: String, place: Place) { self.kind = kind; self.icon = icon; self.place = place }
    }

    /// Home, Work, favourites, then the other recents.
    public var entries: [Entry] {
        var r: [Entry] = []
        if let h = home { r.append(Entry(kind: "Home", icon: "house.fill", place: h)) }
        if let w = work { r.append(Entry(kind: "Work", icon: "briefcase.fill", place: w)) }
        r += favourites.map { Entry(kind: "Favourite", icon: "star.fill", place: $0) }
        r += otherRecents.map { Entry(kind: "Recent", icon: "clock", place: $0) }
        return r
    }

    /// What the list shows: `entries` without a spot appearing twice (Home wins over Work, then favourites), at most
    /// `displayLimit` rows. The rest stay reachable by typing.
    public var displayEntries: [Entry] {
        var seen = Set<String>()
        return Array(entries.filter { seen.insert($0.place.id).inserted }.prefix(Self.displayLimit))
    }

    /// Recents not already listed as Home, Work or a favourite.
    public var otherRecents: [Place] { recents.filter { $0.id != home?.id && $0.id != work?.id && !isFavourite($0) } }
}

/// The saved places as one JSON file, on this device only (no network, no iCloud).
public struct PlacesFile {
    public let url: URL
    public init(url: URL) { self.url = url }

    /// Empty places when the file is missing or unreadable.
    public func load() -> Places {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Places.self, from: $0) } ?? Places()
    }

    /// Writes the file and marks it excluded from iCloud and computer backups (#147): saved places are location data,
    /// so they stay on this device. The flag is set after every write because an atomic write replaces the file
    /// and a new file starts without it.
    @discardableResult
    public func save(_ places: Places) -> Bool {
        guard (try? JSONEncoder().encode(places).write(to: url, options: .atomic)) != nil else { return false }
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        var u = url
        try? u.setResourceValues(v)
        return true
    }
}

/// `Places` plus its file: every change is saved at once. The app wraps this in an `@Observable` for SwiftUI.
public struct PlacesStorage {
    public private(set) var places: Places
    private let file: PlacesFile

    public init(file: PlacesFile) { self.file = file; places = file.load() }

    public mutating func addRecent(_ p: Place) { places.addRecent(p); file.save(places) }
    public mutating func toggleFavourite(_ p: Place) { places.toggleFavourite(p); file.save(places) }
    public mutating func setHome(_ p: Place?) { places.home = p; file.save(places) }
    public mutating func setWork(_ p: Place?) { places.work = p; file.save(places) }
    public mutating func clearAll() { places = Places(); file.save(places) }
}
