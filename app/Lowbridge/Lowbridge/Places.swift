import CoreLocation
import Foundation
import Observation

/// A saved destination (LB-054). Coordinates are plain numbers: CLLocationCoordinate2D is not Codable.
struct Place: Codable, Equatable, Identifiable {
    var name: String
    var lat: Double
    var lon: Double
    /// Same spot, same place: coordinates rounded to about 11 m, so a re-picked search hit matches its saved copy.
    var id: String { String(format: "%.4f,%.4f", lat, lon) }
    var coord: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    init(name: String, coord: CLLocationCoordinate2D) {
        self.name = name; lat = coord.latitude; lon = coord.longitude
    }
}

/// Home, work, favourites and recent destinations (LB-054). Pure value logic, no I/O: `PlacesStore` saves it.
struct Places: Codable, Equatable {
    static let recentLimit = 20
    var home: Place?
    var work: Place?
    var favourites: [Place] = []
    var recents: [Place] = []

    func isFavourite(_ p: Place) -> Bool { favourites.contains { $0.id == p.id } }

    /// Moves `p` to the front of the recents without duplicates; keeps the newest `recentLimit`.
    mutating func addRecent(_ p: Place) {
        recents.removeAll { $0.id == p.id }
        recents.insert(p, at: 0)
        recents = Array(recents.prefix(Self.recentLimit))
    }

    mutating func toggleFavourite(_ p: Place) {
        if isFavourite(p) { favourites.removeAll { $0.id == p.id } } else { favourites.append(p) }
    }

    /// One row of the saved-places list: the kind decides the label, icon and position. Derived from the current
    /// state every time, so a place that becomes a favourite (or Home or Work) changes row at once (#123).
    struct Entry: Equatable, Identifiable {
        var kind: String, icon: String, place: Place
        var id: String { kind + place.id }
    }

    /// Home, Work, favourites, then the other recents.
    var entries: [Entry] {
        var r: [Entry] = []
        if let h = home { r.append(Entry(kind: "Home", icon: "house.fill", place: h)) }
        if let w = work { r.append(Entry(kind: "Work", icon: "briefcase.fill", place: w)) }
        r += favourites.map { Entry(kind: "Favourite", icon: "star.fill", place: $0) }
        r += otherRecents.map { Entry(kind: "Recent", icon: "clock", place: $0) }
        return r
    }

    /// Recents not already listed as Home, Work or a favourite.
    var otherRecents: [Place] { recents.filter { $0.id != home?.id && $0.id != work?.id && !isFavourite($0) } }
}

#if DEBUG
extension Places {
    /// Small checks of the list logic; run once at launch in debug builds (no test target yet, see #120).
    static func selfCheck() {
        let a = Place(name: "A", coord: .init(latitude: 35.0, longitude: -78.0))
        let b = Place(name: "B", coord: .init(latitude: 35.1, longitude: -78.1))
        var p = Places()
        p.addRecent(a); p.addRecent(b); p.addRecent(a)  // re-picked: moves to the front, no duplicate
        assert(p.recents.map(\.name) == ["A", "B"])
        assert(p.entries.map(\.kind) == ["Recent", "Recent"])
        p.toggleFavourite(a)  // a recent becomes a favourite: label and position change at once
        assert(p.entries.map { "\($0.kind):\($0.place.name)" } == ["Favourite:A", "Recent:B"])
        p.setHomeForCheck(b)
        assert(p.entries.map { "\($0.kind):\($0.place.name)" } == ["Home:B", "Favourite:A"])
        for i in 0..<30 { p.addRecent(Place(name: "P\(i)", coord: .init(latitude: 36 + Double(i) / 100, longitude: -79))) }
        assert(p.recents.count == Places.recentLimit)
    }
    fileprivate mutating func setHomeForCheck(_ p: Place) { home = p }
}
#endif

/// The saved places in Application Support/places.json, on this device only (no network, no iCloud).
@MainActor @Observable
final class PlacesStore {
    static let shared = PlacesStore()
    private(set) var places: Places
    private let file: URL

    private init() {
        // `create: true` makes the folder: it does not exist by default on iOS, and a write into it would fail silently.
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)) ?? URL.documentsDirectory
        file = dir.appending(path: "places.json")
        places = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Places.self, from: $0) } ?? Places()
        #if DEBUG
        Places.selfCheck()
        #endif
    }

    func addRecent(_ p: Place) { places.addRecent(p); save() }
    func toggleFavourite(_ p: Place) { places.toggleFavourite(p); save() }
    func setHome(_ p: Place?) { places.home = p; save() }
    func setWork(_ p: Place?) { places.work = p; save() }
    func clearAll() { places = Places(); save() }

    private func save() { try? JSONEncoder().encode(places).write(to: file, options: .atomic) }
}
