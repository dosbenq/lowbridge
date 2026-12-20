import XCTest
@testable import LowbridgeTripModel

final class TripExportImportTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("trip-share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func stop(_ id: String, _ kind: StopKind, lat: Double = 35.78, lon: Double = -78.64, nights: Int? = nil) -> Stop {
        Stop(id: id, name: id, lat: lat, lon: lon, kind: kind, stayNights: nights)
    }

    func sampleTrip(id: String = "trip-1", name: String = "Coast", updated: TimeInterval = 1_800_000_000) -> Trip {
        let leg = Leg(from: stop("a", .start), to: stop("b", .overnight, lat: 36.1, lon: -78.9, nights: 2),
                      polyline: [TripPoint(lat: 35.78, lon: -78.64), TripPoint(lat: 35.9, lon: -78.7), TripPoint(lat: 36.1, lon: -78.9)],
                      distanceM: 50_000, durationS: 2_700)
        let group = Group(travellers: [Traveller(id: "t1", name: "Sam", shareWeight: 1)],
                          vehicle: Vehicle(fuelEconomy: .mpg(28), fuelType: .gasoline))
        return Trip(id: id, name: name, created: Date(timeIntervalSince1970: 1_700_000_000), updated: Date(timeIntervalSince1970: updated),
                    startDate: "2027-05-01", group: group, days: [Day(index: 0, date: "2027-05-01", legs: [leg])])
    }

    func memoryStore() throws -> FileTripStore {
        FileTripStore(directory: dir.appendingPathComponent("store", isDirectory: true))
    }

    // MARK: export and import round trip

    func testExportWritesPrettyLowbridgeTripFileThatImportsBack() throws {
        let t = sampleTrip()
        let url = try TripExport.write(t, toDirectory: dir)
        XCTAssertEqual(url.lastPathComponent, "coast.lowbridgetrip")

        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        XCTAssertTrue(text.contains("\n  \"days\""), "pretty-printed with indentation")
        XCTAssertTrue(text.contains("\"schema\" : \"lowbridge.trip.v1\""))
        XCTAssertTrue(text.contains("\"polyline\""))
        XCTAssertTrue(text.contains("\"created\" : \"2023-11-14T22:13:20Z\""))
        XCTAssertFalse(text.contains("\\/"), "slashes are not escaped")

        let back = try TripImport.read(from: url)
        XCTAssertEqual(back, t)
    }

    func testPrettyAndCompactEncodingHoldTheSameTrip() throws {
        let t = sampleTrip()
        XCTAssertEqual(try Trip.decode(TripExport.data(for: t)), try Trip.decode(t.encoded()))
    }

    func testExportRoundsCoordinatesLikeTheStore() throws {
        var t = sampleTrip()
        t.days[0].legs[0].polyline[0] = TripPoint(lat: 35.7812345678, lon: -78.6400004)
        let back = try Trip.decode(TripExport.data(for: t))
        XCTAssertEqual(back.days[0].legs[0].polyline[0], TripPoint(lat: 35.781235, lon: -78.64))
    }

    func testExportRejectsInvalidTripAndWritesNothing() throws {
        var bad = sampleTrip()
        bad.days = []
        XCTAssertThrowsError(try TripExport.write(bad, toDirectory: dir)) { XCTAssertEqual($0 as? TripError, .emptyDays) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }

    func testImportFromDataMatchesImportFromURL() throws {
        let t = sampleTrip()
        let url = try TripExport.write(t, toDirectory: dir)
        XCTAssertEqual(try TripImport.read(try Data(contentsOf: url)), try TripImport.read(from: url))
    }

    // MARK: validation parity

    func testWrongSchemaIsRejected() throws {
        let json = try wrongSchemaJSON(schema: "lowbridge.trip.v2")
        XCTAssertThrowsError(try TripImport.read(json)) { XCTAssertEqual($0 as? TripError, .wrongSchema("lowbridge.trip.v2")) }
    }

    func testWrongVersionIsRejected() throws {
        let json = try replacing(TripExport.data(for: sampleTrip()), "\"version\" : 1", with: "\"version\" : 2")
        XCTAssertThrowsError(try TripImport.read(json)) { XCTAssertEqual($0 as? TripError, .unsupportedVersion(2)) }
    }

    func testInvalidFileFromDiskIsRejectedLikeAStoredTrip() throws {
        let url = dir.appendingPathComponent("bad.lowbridgetrip")
        try wrongSchemaJSON(schema: "something.else.v1").write(to: url)
        XCTAssertThrowsError(try TripImport.read(from: url)) { XCTAssertEqual($0 as? TripError, .wrongSchema("something.else.v1")) }
    }

    func testNotJSONIsRejected() throws {
        XCTAssertThrowsError(try TripImport.read(Data("hello".utf8)))
    }

    // MARK: unreadable file

    func testMissingFileIsUnreadable() {
        let url = dir.appendingPathComponent("missing.lowbridgetrip")
        XCTAssertThrowsError(try TripImport.read(from: url)) {
            guard case TripImportError.unreadable = $0 else { return XCTFail("expected unreadable, got \($0)") }
        }
    }

    func testDirectoryURLIsUnreadable() {
        XCTAssertThrowsError(try TripImport.read(from: dir.appendingPathComponent("store", isDirectory: true))) {
            guard case TripImportError.unreadable = $0 else { return XCTFail("expected unreadable, got \($0)") }
        }
    }

    // MARK: id collisions

    func testImportIntoEmptyStoreKeepsTheId() throws {
        let store = try memoryStore()
        let url = try TripExport.write(sampleTrip(), toDirectory: dir)
        let outcome = try TripImport.importFile(at: url, into: store)
        guard case .imported(let t) = outcome else { return XCTFail("expected imported, got \(outcome)") }
        XCTAssertEqual(t.id, "trip-1")
        XCTAssertEqual(try store.load(id: "trip-1"), sampleTrip())
    }

    func testIdCollisionGivesACopyAndKeepsTheOriginal() throws {
        let store = try memoryStore()
        let original = sampleTrip(name: "Coast")
        try store.save(original)

        var edited = original
        edited.name = "Coast (shared)"
        let outcome = try TripImport.importTrip(edited, into: store, makeID: { "copy-1" })

        guard case .importedAsCopy(let copy, let originalID) = outcome else { return XCTFail("expected importedAsCopy, got \(outcome)") }
        XCTAssertEqual(originalID, "trip-1")
        XCTAssertEqual(copy.id, "copy-1")
        XCTAssertEqual(copy.name, "Coast (shared)")
        XCTAssertEqual(outcome.trip, copy)
        XCTAssertEqual(try store.load(id: "trip-1"), original, "the existing trip is untouched")
        XCTAssertEqual(try store.load(id: "copy-1"), copy)
        XCTAssertEqual(try store.list().trips.count, 2)
    }

    func testCollisionRetriesWhenFreshIdIsAlsoTaken() throws {
        let store = try memoryStore()
        try store.save(sampleTrip(id: "trip-1"))
        try store.save(sampleTrip(id: "fresh-a"))
        var ids = ["trip-1", "fresh-a", "fresh-b"].makeIterator()
        let outcome = try TripImport.importTrip(sampleTrip(), into: store, makeID: { ids.next()! })
        XCTAssertEqual(outcome.trip.id, "fresh-b")
    }

    func testUnreadableExistingFileIsNotOverwritten() throws {
        let store = try memoryStore()
        let storeDir = dir.appendingPathComponent("store", isDirectory: true)
        try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        let corrupt = storeDir.appendingPathComponent("trip-1.json")
        try Data("not a trip".utf8).write(to: corrupt)

        let outcome = try TripImport.importTrip(sampleTrip(), into: store, makeID: { "copy-2" })
        XCTAssertEqual(outcome, .importedAsCopy(try store.load(id: "copy-2"), originalID: "trip-1"))
        XCTAssertEqual(try Data(contentsOf: corrupt), Data("not a trip".utf8))
    }

    func testImportRejectsInvalidTripBeforeTouchingTheStore() throws {
        let store = try memoryStore()
        var bad = sampleTrip()
        bad.id = "../escape"
        XCTAssertThrowsError(try TripImport.importTrip(bad, into: store))
        XCTAssertEqual(try store.list().trips, [])
    }

    // MARK: export file names

    func testSameNameTwiceGetsNumberedNames() throws {
        let a = try TripExport.write(sampleTrip(id: "a"), toDirectory: dir)
        let b = try TripExport.write(sampleTrip(id: "b"), toDirectory: dir)
        let c = try TripExport.write(sampleTrip(id: "c"), toDirectory: dir)
        XCTAssertEqual([a, b, c].map(\.lastPathComponent), ["coast.lowbridgetrip", "coast-2.lowbridgetrip", "coast-3.lowbridgetrip"])
        XCTAssertEqual(try TripImport.read(from: b).id, "b", "the existing file was not replaced")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }
        XCTAssertEqual(leftovers, [], "no temporary files are left behind")
    }

    // MARK: slugs

    func testSlugEdgeCases() {
        XCTAssertEqual(TripExport.slug(from: "Coast Trip"), "coast-trip")
        XCTAssertEqual(TripExport.slug(from: "  Coast   Trip  "), "coast-trip")
        XCTAssertEqual(TripExport.slug(from: "A--B__C"), "a-b-c")
        XCTAssertEqual(TripExport.slug(from: "Ñandú Día"), "nandu-dia")
        XCTAssertEqual(TripExport.slug(from: "Trip 2027!"), "trip-2027")
        XCTAssertEqual(TripExport.slug(from: "../../etc/passwd"), "etc-passwd")
        XCTAssertEqual(TripExport.slug(from: ""), "trip")
        XCTAssertEqual(TripExport.slug(from: "   "), "trip")
        XCTAssertEqual(TripExport.slug(from: "!!!"), "trip")
        XCTAssertEqual(TripExport.slug(from: "日本の旅"), "trip")
        XCTAssertEqual(TripExport.slug(from: "🚗 road trip 🚗"), "road-trip")
    }

    func testLongSlugIsCutAtSixtyWithoutTrailingDash() {
        let name = String(repeating: "abcdefghij ", count: 10)
        let slug = TripExport.slug(from: name)
        XCTAssertLessThanOrEqual(slug.count, TripExport.maxSlugLength)
        XCTAssertFalse(slug.hasSuffix("-"))
        XCTAssertTrue(slug.hasPrefix("abcdefghij-abcdefghij"))

        let edge = String(repeating: "a", count: 59) + " b"
        XCTAssertEqual(TripExport.slug(from: edge), String(repeating: "a", count: 59))
    }

    func testSlugFileNameIsAlwaysSafe() throws {
        for name in ["../x", "a/b\\c", "con", ".hidden", "x\u{0}y", "Coast: Big/Small"] {
            var t = sampleTrip(name: name)
            t.id = "safe-\(abs(name.hashValue))"
            let url = try TripExport.write(t, toDirectory: dir)
            XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, dir.standardizedFileURL, "stays in the folder for \(name)")
            XCTAssertFalse(url.lastPathComponent.hasPrefix("."))
        }
    }

    // MARK: helpers

    /// A trip file with its schema replaced, built from valid bytes so only the schema differs.
    func wrongSchemaJSON(schema: String) throws -> Data {
        try replacing(TripExport.data(for: sampleTrip()), "\"schema\" : \"lowbridge.trip.v1\"", with: "\"schema\" : \"\(schema)\"")
    }

    func replacing(_ data: Data, _ old: String, with new: String) throws -> Data {
        let s = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(s.contains(old), "fixture contains \(old)")
        return Data(s.replacingOccurrences(of: old, with: new).utf8)
    }
}
