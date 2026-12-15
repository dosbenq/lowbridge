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

    /// Recents not already listed as Home, Work or a favourite.
    var otherRecents: [Place] { recents.filter { $0.id != home?.id && $0.id != work?.id && !isFavourite($0) } }
}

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
    }

    func addRecent(_ p: Place) { places.addRecent(p); save() }
    func toggleFavourite(_ p: Place) { places.toggleFavourite(p); save() }
    func setHome(_ p: Place?) { places.home = p; save() }
    func setWork(_ p: Place?) { places.work = p; save() }
    func clearAll() { places = Places(); save() }

    private func save() { try? JSONEncoder().encode(places).write(to: file, options: .atomic) }
}
