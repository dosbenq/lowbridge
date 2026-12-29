import Foundation
import XCTest
@testable import LowbridgeGuidance

final class DriveLogTests: XCTestCase {
    /// A car heading north from a point, one fix a second.
    private struct Car {
        var t = 1_800_000_000.0, lat = 36.0, lon = -78.9
        var recorder = DriveRecorder()
        var finished: [DriveRecord] = []

        mutating func drive(_ speed: Double, for seconds: Int, canStart: Bool = true, limit: Double? = nil) {
            for _ in 0..<seconds {
                t += 1; lat += speed / 111_320
                if let r = recorder.add(DriveSample(time: t, lat: lat, lon: lon, speed_mps: speed, accuracy_m: 5, limit_mps: limit), canStart: canStart) { finished.append(r) }
            }
        }
    }

    func testADriveCountsDistanceTimeAndTopSpeed() throws {
        var car = Car()
        car.drive(15, for: 200)
        let r = try XCTUnwrap(car.recorder.finish())
        XCTAssertEqual(r.distance_m, 15 * 199, accuracy: 20)
        XCTAssertEqual(r.duration_s, 199, accuracy: 1)
        XCTAssertEqual(r.top_mps, 15, accuracy: 0.01)
        XCTAssertEqual(r.slow_s, 0)
        XCTAssertTrue(r.stops.isEmpty)
        XCTAssertFalse(r.line.isEmpty)
    }

    func testWaitingBeforeSettingOffAndWalkingAwayAreNotTheDrive() throws {
        var car = Car()
        car.drive(0, for: 120)                 // the route is planned in the driveway
        car.drive(12, for: 100)
        car.drive(1.3, for: 150)               // parked, walking off with the phone
        let r = try XCTUnwrap(car.recorder.finish())
        XCTAssertEqual(r.duration_s, 99, accuracy: 1)
        XCTAssertEqual(r.distance_m, 12 * 99, accuracy: 20)
        XCTAssertEqual(r.slow_s, 0)
    }

    func testWalkingNeverStartsADrive() {
        var car = Car()
        car.drive(1.4, for: 900)
        XCTAssertFalse(car.recorder.isRecording)
        XCTAssertNil(car.recorder.finish())
    }

    func testNothingStartsWithoutARouteOrFreeDrive() {
        var car = Car()
        car.drive(15, for: 100, canStart: false)
        XCTAssertFalse(car.recorder.isRecording)
    }

    func testARedLightIsSlowTimeAndALongerWaitIsAStop() throws {
        var car = Car()
        car.drive(12, for: 60)
        car.drive(0, for: 45)                  // a light
        car.drive(12, for: 60)
        car.drive(0, for: 240)                 // a pick-up
        car.drive(12, for: 60)
        let r = try XCTUnwrap(car.recorder.finish())
        XCTAssertEqual(r.stops.count, 1)
        XCTAssertEqual(r.stopped_s, 240, accuracy: 2)
        XCTAssertEqual(r.slow_s, 45, accuracy: 2)
        XCTAssertEqual(r.driving_s, r.duration_s - r.stopped_s)
    }

    func testTenMinutesWithoutDrivingEndsTheDrive() throws {
        var car = Car()
        car.drive(12, for: 100)
        car.drive(0, for: 700)
        XCTAssertEqual(car.finished.count, 1)
        XCTAssertFalse(car.recorder.isRecording)
        car.drive(12, for: 100)
        XCTAssertNotNil(car.recorder.finish())
        XCTAssertEqual(car.finished[0].duration_s, 99, accuracy: 1)
    }

    func testAGapWithNoFixesStartsANewDrive() {
        var car = Car()
        car.drive(12, for: 100)
        car.t += 3600; car.lat += 0.2
        car.drive(12, for: 100)
        XCTAssertEqual(car.finished.count, 1)
        XCTAssertEqual(car.finished[0].distance_m, 12 * 99, accuracy: 20)  // the jump is in neither
    }

    func testAShortHopIsNoDrive() {
        var car = Car()
        car.drive(8, for: 30)
        XCTAssertNil(car.recorder.finish())
    }

    func testOneWildSpeedIsNotTheTopSpeedAndRoughFixesAreIgnored() throws {
        var car = Car()
        car.drive(12, for: 100)
        car.drive(40, for: 1)
        car.drive(12, for: 100)
        _ = car.recorder.add(DriveSample(time: car.t + 1, lat: car.lat + 1, lon: car.lon, speed_mps: 60, accuracy_m: 300), canStart: true)
        let r = try XCTUnwrap(car.recorder.finish())
        XCTAssertEqual(r.top_mps, 12, accuracy: 0.01)
        XCTAssertLessThan(r.distance_m, 3000)
    }

    func testTimeOverTheLimitIsOnlyCountedWhereTheLimitIsKnown() throws {
        var car = Car()
        car.drive(20, for: 60)                              // unknown limit
        car.drive(20, for: 60, limit: 15)                   // over
        car.drive(12, for: 60, limit: 15)
        let r = try XCTUnwrap(car.recorder.finish())
        XCTAssertEqual(r.limitKnown_s, 120, accuracy: 1)
        XCTAssertEqual(r.over_s, 60, accuracy: 1)
    }

    func testTheDriveInProgressSurvivesBeingSaved() throws {
        var car = Car()
        car.drive(12, for: 100)
        var again = try JSONDecoder().decode(DriveRecorder.self, from: JSONEncoder().encode(car.recorder))
        XCTAssertEqual(again, car.recorder)
        XCTAssertNotNil(again.finish())
    }

    // MARK: the line

    func testTheLineRoundTrips() {
        let points = [DriveLine.Point(36.00012, -78.90034), DriveLine.Point(36.01, -78.91), DriveLine.Point(35.99, -78.89)]
        let back = DriveLine.decode(DriveLine.encode(points))
        XCTAssertEqual(back.count, 3)
        for (a, b) in zip(points, back) { XCTAssertEqual(a.lat, b.lat, accuracy: 1e-5); XCTAssertEqual(a.lon, b.lon, accuracy: 1e-5) }
        XCTAssertEqual(DriveLine.decode("").count, 0)
        XCTAssertLessThan(DriveLine.decode(String(DriveLine.encode(points).dropLast())).count, 3)
    }

    func testAStraightRoadKeepsItsEndsAndACornerStays() {
        let straight = (0...50).map { DriveLine.Point(36 + Double($0) * 0.0003, -78.9) }
        XCTAssertEqual(DriveLine.simplify(straight, tolerance_m: 12).count, 2)
        let corner = straight + (1...50).map { DriveLine.Point(36.015, -78.9 + Double($0) * 0.0003) }
        XCTAssertEqual(DriveLine.simplify(corner, tolerance_m: 12).count, 3)
    }

    // MARK: files

    func testDrivesAreSavedListedAndDeleted() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "drives-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = DriveFiles(folder: folder)
        XCTAssertEqual(files.all(), [])
        let a = record(start: 1000), b = record(start: 2000)
        XCTAssertTrue(files.save(a)); XCTAssertTrue(files.save(b))
        var car = Car(); car.drive(12, for: 100)
        files.saveCurrent(car.recorder)
        XCTAssertEqual(files.all().map(\.id), [b.id, a.id])        // newest first, and the drive in progress is not one of them
        XCTAssertNotNil(files.loadCurrent())
        files.delete(b.id)
        XCTAssertEqual(files.all().map(\.id), [a.id])
        files.deleteAll()
        XCTAssertEqual(files.all(), [])
        XCTAssertNil(files.loadCurrent())
    }

    // MARK: stats

    private func record(start: Double, km: Double = 10, minutes: Double = 20, from: String? = nil, to: String? = nil) -> DriveRecord {
        var r = DriveRecord(id: "\(Int(start))", start: start, end: start + minutes * 60,
                            from: DriveEnd(lat: 36, lon: -78.9, saved: from), to: DriveEnd(lat: 36.1, lon: -78.9, saved: to))
        r.distance_m = km * 1000
        r.guessPurpose()
        return r
    }

    func testHomeAndWorkIsGuessedAsACommuteAndTheDriversChoiceStays() {
        XCTAssertEqual(record(start: 0, from: "home", to: "work").purpose, .commute)
        XCTAssertEqual(record(start: 0, from: "work", to: "home").purpose, .commute)
        XCTAssertEqual(record(start: 0, from: "home").purpose, .personal)
        XCTAssertEqual(record(start: 0, from: "home", to: "home").purpose, .personal)
        var r = record(start: 0, from: "home", to: "work")
        r.purpose = .work; r.purposeByDriver = true
        r.guessPurpose()
        XCTAssertEqual(r.purpose, .work)
    }

    func testTotalsAndWeeksLeaveOutRidesAsAPassenger() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let lastWeek = now.timeIntervalSince1970 - 7 * 86_400
        var ride = record(start: now.timeIntervalSince1970 - 60, km: 100)
        ride.purpose = .notDriving
        let drives = [record(start: now.timeIntervalSince1970 - 120), record(start: lastWeek, km: 4), ride]
        let weeks = DriveStats.weeks(drives, count: 4, now: now, calendar: calendar)
        XCTAssertEqual(weeks.map(\.totals.drives), [0, 0, 1, 1])
        XCTAssertEqual(weeks[3].totals.distance_m, 10_000)
        XCTAssertEqual(weeks[2].totals.distance_m, 4000)
        XCTAssertEqual(DriveStats.totals(drives, from: .distantPast, to: .distantFuture).distance_m, 14_000)
    }

    func testTheUsualCommuteNeedsThreeDrivesAndSaysEachWay() throws {
        var drives = [20.0, 30, 24].enumerated().map { record(start: Double($0.offset) * 86_400, minutes: $0.element, from: "home", to: "work") }
        drives += [40.0, 50].enumerated().map { record(start: Double($0.offset) * 86_400 + 40_000, minutes: $0.element, from: "work", to: "home") }
        let c = DriveStats.commutes(drives)
        XCTAssertEqual(c.count, 1)
        let way = try XCTUnwrap(c.first)
        XCTAssertTrue(way.toWork)
        XCTAssertEqual(way.typical_s, 24 * 60)
        XCTAssertEqual(way.low_s, 22 * 60)
        XCTAssertEqual(way.high_s, 27 * 60)
    }

    func testFuelNeedsTheDriversOwnNumbers() {
        XCTAssertNil(DriveStats.fuelUSD(distance_m: 1609.344 * 100, mpg: 0, pricePerGallon: 3))
        XCTAssertNil(DriveStats.fuelUSD(distance_m: 1609.344 * 100, mpg: 25, pricePerGallon: 0))
        XCTAssertEqual(DriveStats.fuelUSD(distance_m: 1609.344 * 100, mpg: 25, pricePerGallon: 3)!, 12, accuracy: 0.001)
    }

    func testTheSpreadsheetQuotesNamesAndNeverStartsAFormula() {
        var r = record(start: 1_800_000_000, km: 16.09344)
        r.from.name = "12 Main St, Durham NC"; r.to.name = "=HYPERLINK(\"x\")"; r.purpose = .work
        let lines = DriveStats.csv([r], timeZone: TimeZone(identifier: "UTC")!).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(String(lines[1]), "2027-01-15,08:00,08:20,\"12 Main St, Durham NC\",\"'=HYPERLINK(\"\"x\"\")\",10.0,20,Work")
    }
}
