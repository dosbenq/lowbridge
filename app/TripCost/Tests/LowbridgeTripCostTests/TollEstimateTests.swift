import XCTest
@testable import LowbridgeTripCost

final class TollEstimateTests: XCTestCase {
    func testStateLookupNearBordersOfTheTestTrips() {
        let pts: [(Double, Double, String)] = [
            (35.994, -78.899, "NC"), (37.541, -77.436, "VA"), (40.758, -73.986, "NY"), (42.360, -71.059, "MA"),
            (41.878, -87.630, "IL"), (43.039, -87.907, "WI"), (42.50, -87.85, "IL"), (40.85, -73.95, "NY"),
            (40.85, -74.05, "NJ"), (36.55, -78.0, "VA"), (36.45, -78.0, "NC"), (47.6, -122.3, "WA"),
        ]
        for (la, lo, st) in pts { XCTAssertEqual(TollEstimator.state(lat: la, lon: lo), st, "\(la),\(lo)") }
        XCTAssertNil(TollEstimator.state(lat: 51.5, lon: -0.1))  // London
    }

    func testPerMileRangeFromLength() {
        // 10 mi on an NC toll road: 10 x $0.15 to 10 x $0.46.
        let e = TollEstimator.estimate([TollStretch(name: "Triangle Expressway", kind: "road", lengthMetres: 16_093.44, lat: 35.85, lon: -78.85)])
        XCTAssertEqual(e.low, 1.5, accuracy: 0.01); XCTAssertEqual(e.high, 4.6, accuracy: 0.01)
        XCTAssertTrue(e.isComplete)
    }

    func testNamedFacilityBeatsState() {
        let e = TollEstimator.estimate([TollStretch(name: "Downtown Expressway", kind: "bridge", lengthMetres: 300, lat: 37.53, lon: -77.43)])
        XCTAssertEqual(e.low, 0.90); XCTAssertEqual(e.high, 2.00)
    }

    func testUnknownStateIsUnpricedNotZero() {
        let e = TollEstimator.estimate([TollStretch(name: "toll road", kind: "road", lengthMetres: 5000, lat: 39.0, lon: -76.7)])  // MD: only stale data, not in the table
        XCTAssertFalse(e.isComplete); XCTAssertEqual(e.unpriced.count, 1); XCTAssertEqual(e.low, 0)
        XCTAssertTrue(RouteCostLine.make(distanceMetres: 100_000, tolls: [TollStretch(name: "x", kind: "road", lengthMetres: 5000, lat: 39.0, lon: -76.7)]).text.contains("no estimate"))
    }

    func testCostLine() {
        XCTAssertEqual(RouteCostLine.make(distanceMetres: 160_934, tolls: []).text, "Fuel about $14.00 · no tolls")
        XCTAssertEqual(RouteCostLine.make(distanceMetres: 160_934, tolls: nil).text, "Fuel about $14.00")  // old engine: nothing claimed about tolls
        let l = RouteCostLine.make(distanceMetres: 160_934, tolls: [TollStretch(name: "Downtown Expressway", kind: "road", lengthMetres: 800, lat: 37.53, lon: -77.43)])
        XCTAssertEqual(l.text, "Fuel about $14.00 · tolls $0.90–$2.00")
        XCTAssertTrue(l.fuelIsAssumed)
    }

    func testEveryRateSourceIsListedWithAYear() {
        for (st, r) in TollEstimator.table.states { XCTAssertNotNil(r.note, st) }
        XCTAssertFalse(TollEstimator.table.facilities.isEmpty)
    }
}
