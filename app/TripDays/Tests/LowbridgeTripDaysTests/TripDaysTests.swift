import XCTest
@testable import LowbridgeTripDays

final class TripDaysTests: XCTestCase {
    /// Straight line north, one vertex per `segH` hours, `hours` in total.
    func line(hours: Double, segH: Double = 0.5, stops: [Int] = []) throws -> DayRoute {
        let n = Int((hours / segH).rounded()) + 1
        let pts = (0..<n).map { [35.0 + Double($0) * 0.01, -78.0] }
        return try DayRoute(points: pts, segmentDurationsS: Array(repeating: segH * 3600, count: n - 1),
                            segmentDistancesM: Array(repeating: 1000, count: n - 1), mustStops: stops)
    }

    func testFourteenHoursAtSixIsThreeDays() throws {
        let days = try DaySplitter.split(line(hours: 14))
        XCTAssertEqual(days.map { $0.durationS / 3600 }, [6, 6, 2])
        XCTAssertTrue(days.allSatisfy { !$0.overLimit })
        XCTAssertEqual(days[0].endIndex, days[1].startIndex)
        XCTAssertEqual(days[1].endIndex, days[2].startIndex)
        XCTAssertEqual(days.last?.endIndex, 28)
        XCTAssertEqual(days.reduce(0) { $0 + $1.distanceM }, 28_000, accuracy: 1e-9)
        XCTAssertEqual(days[0].points.count, 13)
        XCTAssertEqual(days[0].endPoint, days[1].startPoint)
    }

    func testTinyLastDayIsRebalanced() throws {
        let days = try DaySplitter.split(line(hours: 12.5))
        XCTAssertEqual(days.count, 3)
        XCTAssertTrue(days.allSatisfy { $0.durationS <= 6 * 3600 })
        XCTAssertGreaterThanOrEqual(days.last!.durationS, 0.25 * 6 * 3600)
        XCTAssertEqual(days.reduce(0) { $0 + $1.durationS }, 12.5 * 3600, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(days.map(\.durationS).max()! - days.map(\.durationS).min()!, 1.0 * 3600 + 1)
    }

    func testMustStopInLastQuarterIsPreferred() throws {
        // Stop at 5h (vertex 10): in the last 25% of the 6h window -> day 1 ends there.
        let days = try DaySplitter.split(line(hours: 14, stops: [10]))
        XCTAssertEqual(days[0].endIndex, 10)
        XCTAssertTrue(days[0].endsAtMustStop)
        // Stop at 3h (vertex 6) is too early: ignored.
        let early = try DaySplitter.split(line(hours: 14, stops: [6]))
        XCTAssertEqual(early[0].endIndex, 12)
        XCTAssertFalse(early[0].endsAtMustStop)
        // Two candidates: the later one wins.
        let two = try DaySplitter.split(line(hours: 14, stops: [9, 11]))
        XCTAssertEqual(two[0].endIndex, 11)
    }

    func testSingleHugeSegmentIsFlagged() throws {
        let pts: [[Double]] = [[35, -78], [36, -78], [37, -78], [38, -78]]
        let r = try DayRoute(points: pts, segmentDurationsS: [3600.0, 32400.0, 3600.0], segmentDistancesM: [1.0, 2.0, 3.0])
        let days = try DaySplitter.split(r)
        XCTAssertEqual(days.map(\.overLimit), [false, true, false])
        XCTAssertEqual(days[1].durationS, 9 * 3600)
        XCTAssertEqual(days.count, 3)
    }

    func testClosedLoop() throws {
        let pts: [[Double]] = [[35, -78], [35, -77], [36, -77], [36, -78], [35, -78]]
        let r = try DayRoute(points: pts, segmentDurationsS: Array(repeating: 4 * 3600, count: 4),
                             segmentDistancesM: Array(repeating: 100, count: 4))
        let days = try DaySplitter.split(r)
        XCTAssertEqual(days.map { $0.durationS / 3600 }, [4, 4, 4, 4])
        XCTAssertEqual(days.first!.startPoint, days.last!.endPoint)
        XCTAssertEqual(days.last!.endIndex, 4)
    }

    func testRejectsBadInput() {
        XCTAssertThrowsError(try DayRoute(points: [[35, -78]], totalDurationS: 100)) { XCTAssertEqual($0 as? TripDaysError, .tooFewPoints) }
        XCTAssertThrowsError(try DayRoute(points: [], totalDurationS: 100))
        XCTAssertThrowsError(try DayRoute(points: [[35, -78], [95, 0]], totalDurationS: 100)) { XCTAssertEqual($0 as? TripDaysError, .invalidPoint(index: 1)) }
        XCTAssertThrowsError(try DayRoute(points: [[35, -78], [36, -78]], totalDurationS: .nan))
        XCTAssertThrowsError(try DayRoute(points: [[35, -78], [36, -78]], totalDurationS: 1, mustStops: [5])) { XCTAssertEqual($0 as? TripDaysError, .invalidMustStop(5)) }
        XCTAssertThrowsError(try DaySplitter.split(line(hours: 2), options: DaySplitOptions(maxDriveHours: 0))) { XCTAssertEqual($0 as? TripDaysError, .invalidLimit) }
    }

    func testConstantSpeedFallbackAndPerDayLimit() throws {
        let pts = (0..<13).map { [35.0 + Double($0) * 0.1, -78.0] }
        let r = try DayRoute(points: pts, totalDurationS: 12 * 3600)
        XCTAssertEqual(r.cumulativeDurationS[5], 5 * 3600, accuracy: 1)
        let days = try DaySplitter.split(r, options: DaySplitOptions(maxDriveHours: 6, maxDriveHoursPerDay: [0: 3]))
        XCTAssertEqual(days[0].durationS / 3600, 3, accuracy: 0.01)
        XCTAssertEqual(days[0].limitHours, 3)
        XCTAssertEqual(days.count, 3)
    }

    func testDeterministicAndNearestVertex() throws {
        let r = try line(hours: 20, stops: [5, 11, 23])
        XCTAssertEqual(try DaySplitter.split(r), try DaySplitter.split(r))
        XCTAssertEqual(r.nearestVertex(to: [35.0301, -78.0]), 3)
    }
}
