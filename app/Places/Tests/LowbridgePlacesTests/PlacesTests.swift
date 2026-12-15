import XCTest
@testable import LowbridgePlaces

final class PlacesTests: XCTestCase {
    private func p(_ name: String, _ i: Int = 0) -> Place {
        Place(name: name, lat: 35 + Double(i) / 100, lon: -78)
    }

    func testRecentsCapAt20KeepsNewest() {
        var s = Places()
        for i in 0..<30 { s.addRecent(p("P\(i)", i)) }
        XCTAssertEqual(s.recents.count, 20)
        XCTAssertEqual(s.recents.first?.name, "P29")
        XCTAssertEqual(s.recents.last?.name, "P10")
    }

    func testDedupMovesToFrontNoDuplicate() {
        var s = Places()
        s.addRecent(p("A", 1)); s.addRecent(p("B", 2)); s.addRecent(p("A", 1))
        XCTAssertEqual(s.recents.map(\.name), ["A", "B"])
    }

    func testDedupByRoundedCoordinates() {
        var s = Places()
        s.addRecent(Place(name: "Cafe", lat: 35.99001, lon: -78.90001))
        s.addRecent(Place(name: "Cafe again", lat: 35.99003, lon: -78.90004))  // within about 11 m
        XCTAssertEqual(s.recents.count, 1)
        XCTAssertEqual(s.recents[0].name, "Cafe again")
        s.addRecent(Place(name: "Elsewhere", lat: 35.9910, lon: -78.9000))
        XCTAssertEqual(s.recents.count, 2)
    }

    func testNewestFirst() {
        var s = Places()
        s.addRecent(p("A", 1)); s.addRecent(p("B", 2)); s.addRecent(p("C", 3))
        XCTAssertEqual(s.recents.map(\.name), ["C", "B", "A"])
    }

    func testToggleFavourite() {
        var s = Places()
        s.toggleFavourite(p("A", 1))
        XCTAssertTrue(s.isFavourite(p("A", 1)))
        s.toggleFavourite(p("A", 1))
        XCTAssertFalse(s.isFavourite(p("A", 1)))
    }

    func testEntriesOrderAndLabels() {
        var s = Places()
        s.addRecent(p("A", 1)); s.addRecent(p("B", 2))
        XCTAssertEqual(s.entries.map(\.kind), ["Recent", "Recent"])
        s.toggleFavourite(p("A", 1))  // a recent becomes a favourite: label and position change at once
        XCTAssertEqual(s.entries.map { "\($0.kind):\($0.place.name)" }, ["Favourite:A", "Recent:B"])
        s.home = p("B", 2)
        XCTAssertEqual(s.entries.map { "\($0.kind):\($0.place.name)" }, ["Home:B", "Favourite:A"])
        s.work = p("W", 3)
        XCTAssertEqual(s.entries.map(\.kind), ["Home", "Work", "Favourite"])
        XCTAssertEqual(s.entries.map(\.icon), ["house.fill", "briefcase.fill", "star.fill"])
    }

    func testDisplayListMax8NoRepeats() {
        var s = Places(home: p("Home", 50), work: p("Work", 51))
        s.favourites = [p("F1", 52), p("F2", 53)]
        for i in 0..<20 { s.addRecent(p("R\(i)", i)) }
        s.addRecent(p("Home", 50))  // Home also a recent: must not repeat
        s.favourites.append(p("Home", 50))  // and also a favourite
        let shown = s.displayEntries
        XCTAssertEqual(shown.count, 8)
        XCTAssertEqual(shown.prefix(4).map(\.place.name), ["Home", "Work", "F1", "F2"])
        XCTAssertEqual(Set(shown.map(\.place.id)).count, shown.count)
        XCTAssertEqual(shown.map(\.kind).filter { $0 == "Recent" }.count, 4)
    }

    func testHomeEqualsWorkShownOnce() {
        let s = Places(home: p("Home", 1), work: p("Work", 1))
        XCTAssertEqual(s.displayEntries.map(\.kind), ["Home"])
    }

    func testEmptyDisplayList() {
        XCTAssertTrue(Places().displayEntries.isEmpty)
    }

    func testJSONRoundTripAndFormat() throws {
        var s = Places(home: p("Home", 1), work: p("Work", 2))
        s.toggleFavourite(p("Fav", 3)); s.addRecent(p("Rec", 4))
        let back = try JSONDecoder().decode(Places.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        // The on-disk format of the shipped app: name, lat, lon per place.
        let old = #"{"favourites":[],"recents":[{"name":"X","lat":35.5,"lon":-78.5}],"home":{"name":"H","lat":35.1,"lon":-78.1}}"#
        let decoded = try JSONDecoder().decode(Places.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.home?.name, "H")
        XCTAssertEqual(decoded.recents.map(\.name), ["X"])
        XCTAssertNil(decoded.work)
    }

    private func tempFile() -> PlacesFile {
        PlacesFile(url: FileManager.default.temporaryDirectory.appendingPathComponent("places-\(UUID().uuidString).json"))
    }

    func testStorageSavesAndReloads() {
        let f = tempFile()
        defer { try? FileManager.default.removeItem(at: f.url) }
        var st = PlacesStorage(file: f)
        XCTAssertEqual(st.places, Places())
        st.addRecent(p("A", 1)); st.setHome(p("H", 2)); st.setWork(p("W", 3)); st.toggleFavourite(p("F", 4))
        let reloaded = PlacesStorage(file: f)
        XCTAssertEqual(reloaded.places, st.places)
        XCTAssertEqual(reloaded.places.home?.name, "H")
        st.setHome(nil)
        XCTAssertNil(PlacesStorage(file: f).places.home)
    }

    func testClearAll() {
        let f = tempFile()
        defer { try? FileManager.default.removeItem(at: f.url) }
        var st = PlacesStorage(file: f)
        st.addRecent(p("A", 1)); st.setHome(p("H", 2)); st.toggleFavourite(p("F", 3))
        st.clearAll()
        XCTAssertEqual(st.places, Places())
        XCTAssertEqual(PlacesStorage(file: f).places, Places())
    }

    func testCorruptFileGivesEmptyPlaces() throws {
        let f = tempFile()
        defer { try? FileManager.default.removeItem(at: f.url) }
        try Data("not json".utf8).write(to: f.url)
        XCTAssertEqual(f.load(), Places())
    }

    /// Stops added from search are saved as recents the same way as destinations (#123).
    func testStopsFromSearchBecomeRecents() {
        var s = Places()
        s.addRecent(p("Destination", 1))
        s.addRecent(p("Stop", 2))
        XCTAssertEqual(s.recents.map(\.name), ["Stop", "Destination"])
    }

    /// #147: the saved file is excluded from backups, also after a second (atomic, file-replacing) save.
    func testSavedFileIsExcludedFromBackup() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = PlacesFile(url: dir.appending(path: "places.json"))
        for name in ["A", "B"] {
            XCTAssertTrue(file.save(Places(home: Place(name: name, lat: 35, lon: -78))))
            #if canImport(ObjectiveC)  // the backup-exclusion flag is an Apple file attribute; a no-op on Linux
            let values = try file.url.resourceValues(forKeys: [.isExcludedFromBackupKey])
            XCTAssertEqual(values.isExcludedFromBackup, true, "after saving \(name)")
            #endif
        }
        XCTAssertEqual(file.load().home?.name, "B")
    }
}
