import CoreLocation
import Foundation
import LowbridgePlaces
import Observation

/// The value logic lives in the LowbridgePlaces package (tested in CI). This file is the app-side glue.
extension Place {
    init(name: String, coord: CLLocationCoordinate2D) { self.init(name: name, lat: coord.latitude, lon: coord.longitude) }
    var coord: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

/// The saved places in Application Support/places.json, on this device only (no network, no iCloud).
@MainActor @Observable
final class PlacesStore {
    static let shared = PlacesStore()
    private var storage: PlacesStorage
    var places: Places { storage.places }

    private init() {
        // `create: true` makes the folder: it does not exist by default on iOS, and a write into it would fail silently.
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)) ?? URL.documentsDirectory
        storage = PlacesStorage(file: PlacesFile(url: dir.appending(path: "places.json")))
    }

    func addRecent(_ p: Place) { storage.addRecent(p) }
    func toggleFavourite(_ p: Place) { storage.toggleFavourite(p); namesChanged() }
    func setHome(_ p: Place?) { storage.setHome(p); namesChanged() }
    func setWork(_ p: Place?) { storage.setWork(p); namesChanged() }
    func clearAll() { storage.clearAll(); namesChanged() }
    /// Siri's "drive to <name> with Lowbridge" is built from the saved places' names.
    private func namesChanged() { LowbridgeShortcuts.updateAppShortcutParameters() }
}
