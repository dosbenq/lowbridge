import XCTest
@testable import LowbridgeTripModel

final class TripTests: XCTestCase {
    static func stop(_ id: String, _ kind: StopKind, lat: Double = 35.78, lon: Double = -78.64, nights: Int? = nil) -> Stop {
        Stop(id: id, name: id, lat: lat, lon: lon, kind: kind, stayNights: nights)
    }
    func stop(_ id: String, _ kind: StopKind, lat: Double = 35.78, lon: Double = -78.64, nights: Int? = nil) -> Stop { Self.stop(id, kind, lat: lat, lon: lon, nights: nights) }

    func sampleTrip(id: String = "trip-1", updated: TimeInterval = 1_800_000_000) -> Trip { Self.sample(id: id, updated: updated) }
    static func sample(id: String = "trip-1", updated: TimeInterval = 1_800_000_000) -> Trip {
        let leg = Leg(from: Self.stop("a", .start), to: Self.stop("b", .overnight, lat: 36.1, lon: -78.9, nights: 2),
                      polyline: [TripPoint(lat: 35.78, lon: -78.64), TripPoint(lat: 35.9, lon: -78.7), TripPoint(lat: 36.1, lon: -78.9)],
                      distanceM: 50_000, durationS: 2_700)
        let group = Group(travellers: [Traveller(id: "t1", name: "Sam", shareWeight: 1), Traveller(id: "t2", name: "Kid", shareWeight: 0.5)],
                          vehicle: Vehicle(fuelEconomy: .mpg(28), fuelType: .gasoline))
        return Trip(id: id, name: "Coast", created: Date(timeIntervalSince1970: 1_700_000_000), updated: Date(timeIntervalSince1970: updated),
                    startDate: "2027-05-01", group: group, days: [Day(index: 0, date: "2027-05-01", legs: [leg])])
    }

    func testRoundTripAndStableJSON() throws {
        let t = sampleTrip()
        let data = try t.encoded()
        XCTAssertEqual(try Trip.decode(data), t)
        XCTAssertEqual(try t.encoded(), data)
        let s = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(s.contains("\"schema\":\"lowbridge.trip.v1\""))
        XCTAssertTrue(s.contains("\"version\":1"))
        XCTAssertTrue(s.contains("\"polyline\":[[35.78,-78.64],[35.9,-78.7],[36.1,-78.9]]"))
        XCTAssertTrue(s.contains("\"created\":\"2023-11-14T22:13:20Z\""))
    }

    func testCoordinatesRoundedToSixDecimals() throws {
        var t = sampleTrip()
        t.days[0].legs[0].polyline[0] = TripPoint(lat: 35.12345678, lon: -78.98765432)
        let back = try Trip.decode(t.encoded())
        XCTAssertEqual(back.days[0].legs[0].polyline[0], TripPoint(lat: 35.123457, lon: -78.987654))
    }

    func testLegFromGeoJSONFlipsToLatLon() throws {
        let leg = try Leg(from: stop("a", .start), to: stop("b", .end), geoJSONCoordinates: [[-78.64, 35.78], [-78.9, 36.1]], distanceM: 1, durationS: 1)
        XCTAssertEqual(leg.polyline, [TripPoint(lat: 35.78, lon: -78.64), TripPoint(lat: 36.1, lon: -78.9)])
        XCTAssertThrowsError(try Leg(from: stop("a", .start), to: stop("b", .end), geoJSONCoordinates: [[1]], distanceM: 1, durationS: 1))
    }

    func testLegFromTuplePolyline() {
        let leg = Leg(from: stop("a", .start), to: stop("b", .end), polyline: [(lat: 1.0, lon: 2.0), (lat: 3.0, lon: 4.0)], distanceM: 1, durationS: 1)
        XCTAssertEqual(leg.polyline[1], TripPoint(lat: 3, lon: 4))
    }

    func testFuelEconomyConversionAndCoding() throws {
        XCTAssertEqual(FuelEconomy.mpg(30).litresPer100km, 7.84, accuracy: 0.01)
        XCTAssertEqual(FuelEconomy.litresPer100km(8).litresPer100km, 8)
        let d = try JSONEncoder().encode(FuelEconomy.litresPer100km(7.5))
        XCTAssertEqual(try JSONDecoder().decode(FuelEconomy.self, from: d), .litresPer100km(7.5))
    }

    func testRejectsWrongSchemaAndVersion() {
        var t = sampleTrip()
        t.schema = "lowbridge.trip.v2"
        XCTAssertThrowsError(try t.encoded()) { XCTAssertEqual($0 as? TripError, .wrongSchema("lowbridge.trip.v2")) }
        t = sampleTrip(); t.version = 2
        XCTAssertThrowsError(try t.validate()) { XCTAssertEqual($0 as? TripError, .unsupportedVersion(2)) }
    }

    func testRejectsBadCoordinates() throws {
        for (lat, lon) in [(Double.nan, 0.0), (0, .infinity), (91, 0), (0, -181)] {
            var t = sampleTrip()
            t.days[0].legs[0].polyline[1] = TripPoint(lat: lat, lon: lon)
            XCTAssertThrowsError(try t.validate()) { XCTAssertEqual($0 as? TripError, .badCoordinate(path: "days[0].legs[0].polyline[1]")) }
        }
        var t = sampleTrip()
        t.days[0].legs[0].to.lat = 200
        XCTAssertThrowsError(try t.validate())
        // decode path: a JSON point with 3 elements or out of range
        let good = String(decoding: try sampleTrip().encoded(), as: UTF8.self)
        let bad3 = good.replacingOccurrences(of: "[35.9,-78.7]", with: "[35.9,-78.7,1]")
        XCTAssertThrowsError(try Trip.decode(Data(bad3.utf8)))
        let oor = good.replacingOccurrences(of: "[35.9,-78.7]", with: "[95,-78.7]")
        XCTAssertThrowsError(try Trip.decode(Data(oor.utf8)))
    }

    func testRejectsEmptyDaysLegsAndShortPolyline() {
        var t = sampleTrip(); t.days = []
        XCTAssertThrowsError(try t.validate()) { XCTAssertEqual($0 as? TripError, .emptyDays) }
        t = sampleTrip(); t.days[0].legs = []
        XCTAssertThrowsError(try t.validate()) { XCTAssertEqual($0 as? TripError, .emptyLegs(day: 0)) }
        t = sampleTrip(); t.days[0].legs[0].polyline = [TripPoint(lat: 1, lon: 1)]
        XCTAssertThrowsError(try t.validate())
        t = sampleTrip(); t.days[0].index = 3
        XCTAssertThrowsError(try t.validate()) { XCTAssertEqual($0 as? TripError, .badDayIndex(position: 0, index: 3)) }
    }

    func testRejectsBadNumbersDatesAndIDs() {
        var t = sampleTrip(); t.group.travellers[0].shareWeight = 0
        XCTAssertThrowsError(try t.validate())
        t = sampleTrip(); t.group.vehicle?.fuelEconomy = .mpg(.nan)
        XCTAssertThrowsError(try t.validate())
        t = sampleTrip(); t.days[0].legs[0].distanceM = -1
        XCTAssertThrowsError(try t.validate())
        t = sampleTrip(); t.startDate = "2027-02-30"
        XCTAssertThrowsError(try t.validate()) { XCTAssertEqual($0 as? TripError, .badDate(path: "start_date")) }
        t = sampleTrip(id: "../evil")
        XCTAssertThrowsError(try t.validate())
    }
}

final class TripStoreTests: XCTestCase {
    var dir: URL!
    var store: FileTripStore!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("trips-\(UUID().uuidString)")
        store = FileTripStore(directory: dir)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testCRUD() throws {
        XCTAssertEqual(try store.list(), TripListing(trips: [], failures: []))  // directory not created yet
        let a = TripTests.sample(id: "a", updated: 1_800_000_000)
        let b = TripTests.sample(id: "b", updated: 1_900_000_000)
        try store.save(a); try store.save(b)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.json").path))
        XCTAssertEqual(try store.load(id: "a"), a)
        XCTAssertEqual(try store.list().trips.map(\.id), ["b", "a"])  // newest first
        var a2 = a; a2.name = "Renamed"
        try store.save(a2)
        XCTAssertEqual(try store.load(id: "a").name, "Renamed")
        XCTAssertEqual(try store.list().trips.count, 2)
        try store.delete(id: "a")
        XCTAssertEqual(try store.list().trips.map(\.id), ["b"])
        XCTAssertThrowsError(try store.load(id: "a")) { XCTAssertEqual($0 as? TripStoreError, .notFound("a")) }
        XCTAssertThrowsError(try store.delete(id: "a")) { XCTAssertEqual($0 as? TripStoreError, .notFound("a")) }
    }

    func testSaveRejectsInvalidAndBadID() throws {
        var t = TripTests.sample(); t.days = []
        XCTAssertThrowsError(try store.save(t))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("trip-1.json").path))
        XCTAssertThrowsError(try store.load(id: "../x")) { XCTAssertEqual($0 as? TripStoreError, .badID("../x")) }
    }

    func testCorruptFileIsSkippedAndReported() throws {
        try store.save(TripTests.sample(id: "good"))
        try Data("{not json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        let wrong = String(decoding: try TripTests.sample(id: "other").encoded(), as: UTF8.self)
            .replacingOccurrences(of: "lowbridge.trip.v1", with: "lowbridge.trip.v9")
        try Data(wrong.utf8).write(to: dir.appendingPathComponent("other.json"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("notes.txt"))  // ignored, not a trip file
        let l = try store.list()
        XCTAssertEqual(l.trips.map(\.id), ["good"])
        XCTAssertEqual(l.failures.map(\.fileName), ["broken.json", "other.json"])
        XCTAssertThrowsError(try store.load(id: "broken"))
    }
}
