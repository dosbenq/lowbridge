import XCTest
@testable import LowbridgeTripCost

final class TollEstimateTests: XCTestCase {
    func testStateLookupNearBordersOfTheTestTrips() {
        let pts: [(Double, Double, String)] = [
            (35.994, -78.899, "NC"), (37.541, -77.436, "VA"), (40.758, -73.986, "NY"), (42.360, -71.059, "MA"),
            (41.878, -87.630, "IL"), (43.039, -87.907, "WI"), (42.45, -87.85, "IL"), (40.85, -73.95, "NY"),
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

    func testFacilityWithoutAFigureStaysUnpriced() {
        let e = TollEstimator.estimate([TollStretch(name: "New England Thruway", kind: "road", lengthMetres: 6400, lat: 40.9, lon: -73.78)])
        XCTAssertEqual(e.unpriced.count, 1); XCTAssertEqual(e.low, 0)
    }

    func testUnknownStateIsUnpricedNotZero() {
        let e = TollEstimator.estimate([TollStretch(name: "toll road", kind: "road", lengthMetres: 5000, lat: 39.0, lon: -76.7)])  // MD: only stale data, not in the table
        XCTAssertFalse(e.isComplete); XCTAssertEqual(e.unpriced.count, 1); XCTAssertEqual(e.low, 0)
        XCTAssertTrue(RouteCostLine.make(distanceMetres: 100_000, tolls: [TollStretch(name: "x", kind: "road", lengthMetres: 5000, lat: 39.0, lon: -76.7)]).text.contains("tolls not included: 1 road with no rate"))
    }

    func testCostLine() {
        XCTAssertEqual(RouteCostLine.make(distanceMetres: 160_934, tolls: []).text, "Fuel about $14 · no tolls")
        XCTAssertEqual(RouteCostLine.make(distanceMetres: 160_934, tolls: nil).text, "Fuel about $14")  // old engine: nothing claimed about tolls
        let l = RouteCostLine.make(distanceMetres: 160_934, tolls: [TollStretch(name: "Downtown Expressway", kind: "road", lengthMetres: 800, lat: 37.53, lon: -77.43)])
        XCTAssertEqual(l.text, "Fuel about $14 · tolls $0.90–$2.00")
        XCTAssertTrue(l.fuelIsAssumed)
    }

    func testEveryRateSourceIsListedWithAYear() {
        for (st, r) in TollEstimator.table.states { XCTAssertNotNil(r.note, st) }
        XCTAssertFalse(TollEstimator.table.facilities.isEmpty)
    }

    /// The three NAV-12 trips as the engine returned them from the US cells (data/nav12, 2026-12-22): lengths in miles, start points.
    func testTheThreeTripsFromTheCells() {
        func line(_ miles: Double, _ s: [(String, String, Double, Double, Double)]) -> RouteCostLine {
            RouteCostLine.make(distanceMetres: miles * 1609.344, tolls: s.map { TollStretch(name: $0.0, kind: $0.1, lengthMetres: $0.2 * 1609.344, lat: $0.3, lon: $0.4) })
        }
        let dr = line(150.2, [("Downtown Expressway", "bridge", 0.6, 37.530114, -77.429709)])
        XCTAssertEqual(dr.text, "Fuel about $21 · tolls $0.90–$2.00")
        let nb = line(211.4, [("Robert F. Kennedy Bridge", "bridge", 1.0, 40.797273, -73.929158), ("New England Thruway", "road", 4.0, 40.914789, -73.782902),
                              ("Massachusetts Turnpike", "road", 12.9, 42.117343, -72.07372), ("Massachusetts Turnpike", "road", 39.3, 42.220091, -71.759331)])
        XCTAssertEqual(nb.tolls?.low ?? 0, 7.46, accuracy: 0.001); XCTAssertEqual(nb.tolls?.high ?? 0, 12.03, accuracy: 0.001)
        XCTAssertEqual(nb.tolls?.unpriced.count, 3)
        XCTAssertEqual(nb.text, "Fuel about $30 · tolls $7.46–$12, plus tolls on 2 roads with no rate")
        XCTAssertEqual(nb.tolls?.stretches.map(\.state), ["NY", "NY", "MA", "MA"])
        let cm = line(92.1, [("Tri-State Tollway", "road", 20.2, 42.140407, -87.790096), ("Tri-State Tollway", "road", 8.3, 42.370551, -87.942175)])
        XCTAssertEqual(cm.tolls?.low ?? 0, 28.5 * 0.07, accuracy: 0.001); XCTAssertEqual(cm.tolls?.high ?? 0, 28.5 * 0.14, accuracy: 0.001)
        XCTAssertTrue(cm.tolls?.isComplete == true)
    }
}
