import XCTest
@testable import LowbridgeGuidance

final class ApproachShapeTests: XCTestCase {
    private let lat = 36.0, lon = -78.9
    /// Metres east and north of a fixed point.
    private func at(_ east: Double, _ north: Double) -> GeoPoint {
        GeoPoint(latitude: lat + north / 111_195, longitude: lon + east / (cos(lat * .pi / 180) * 111_195))
    }

    func testArrivalPointsUpAndTheSideMatches() throws {
        // driving east, the place 20 m to the south: on the right
        let a = try XCTUnwrap(Approach.of(route: [at(-300, 0), at(-100, 0), at(0, 0)], destination: at(0, -20)))
        XCTAssertEqual(a.side, .right)
        XCTAssertEqual(a.road.last?.ahead ?? 1, 0, accuracy: 0.5)
        XCTAssertEqual(a.road.first?.ahead ?? 0, -110, accuracy: 1)  // cut to the length asked for
        XCTAssertEqual(a.road.first?.right ?? 1, 0, accuracy: 1)
    }

    func testATurnBeforeTheEndComesFromTheSide() throws {
        // north, then east: the earlier piece lies to the right of an eastward arrival (south of the last road)
        let a = try XCTUnwrap(Approach.of(route: [at(0, -200), at(0, 0), at(60, 0)], destination: at(60, 25)))
        XCTAssertEqual(a.side, .left)
        XCTAssertEqual(a.road.first?.right ?? 0, 50, accuracy: 1)
        XCTAssertEqual(a.road.first?.ahead ?? 0, -60, accuracy: 1)
    }

    func testOnTheRoadTheSideIsNotKnown() throws {
        let a = try XCTUnwrap(Approach.of(route: [at(-300, 0), at(0, 0)], destination: at(0, -2)))
        XCTAssertNil(a.side)
    }

    func testTooShortToDraw() {
        XCTAssertNil(Approach.of(route: [at(-10, 0), at(0, 0)], destination: at(0, -20)))
        XCTAssertNil(Approach.of(route: [at(0, 0)], destination: at(0, -20)))
    }
}
