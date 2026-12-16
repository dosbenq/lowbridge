import Foundation
import XCTest
@testable import LowbridgeEngine

/// #182: `prepare(progress:)` reports a rising fraction ending at 1, builds the index once, and routes the same afterwards.
final class PrepareTests: XCTestCase {
    func testProgressRisesToOneAndIndexIsBuiltOnce() throws {
        let e = try Engine(graphPath: CancelTests.graph)
        var seen: [Double] = []
        e.prepare { seen.append($0) }
        XCTAssertGreaterThan(seen.count, 10)
        XCTAssertEqual(seen.last, 1)
        XCTAssertEqual(seen, seen.sorted())
        XCTAssertTrue(seen.allSatisfy { (0...1).contains($0) })
        var again: [Double] = []
        e.prepare { again.append($0) }  // already built: only the closing reports
        XCTAssertEqual(again, [0.8, 0.9, 1])
        var req = RouteRequest(origin: Coordinate(lat: 35.95, lon: -78.94), destination: Coordinate(lat: 36.05, lon: -78.9))
        req.departure_time = "2026-12-16T15:00:00Z"
        XCTAssertEqual(e.route(req).status, "ok")
    }
}
