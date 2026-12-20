import XCTest
import LowbridgeStayPrices
@testable import LowbridgeTripCost

final class TripCostTests: XCTestCase {
    func testMpgAndLitresPer100kmAgree() {
        // 30 mpg US is about 7.84 L/100km.
        let l = FuelEconomy.mpgUS(30).litresPer100km!
        XCTAssertEqual(l, 7.8403, accuracy: 0.001)
        let km = TripDay(distanceMetres: 250_000)
        let a = TripCost.estimate(.init(days: [km], vehicle: .init(economy: .mpgUS(30), price: .perGallonUS(4))))
        let b = TripCost.estimate(.init(days: [km], vehicle: .init(economy: .litresPer100km(l), price: .perLitre(4 / FuelEconomy.litresPerUSGallon))))
        XCTAssertEqual(a.fuelTotal, b.fuelTotal, accuracy: 1e-9)
        // 250 km = 155.34 mi / 30 mpg = 5.178 gal * $4
        XCTAssertEqual(a.fuelTotal, 20.71, accuracy: 0.01)
    }

    func testInvalidFuelCountsAsZeroWithAssumption() {
        let r = TripCost.estimate(.init(days: [.init(distanceMetres: 1000)], vehicle: .init(economy: .mpgUS(0), price: .perLitre(1))))
        XCTAssertEqual(r.fuelTotal, 0)
        XCTAssertTrue(r.assumptions.contains { $0.contains("fuel economy was invalid") })
    }

    func testDefaultVehicleIsLabelledAssumption() {
        let r = TripCost.estimate(.init(days: [.init(distanceMetres: 100_000)]))
        XCTAssertTrue(r.isEstimate)
        XCTAssertEqual(r.currency, "USD")
        XCTAssertTrue(r.assumptions.contains { $0.contains("assumed default (25 mpg)") })
        XCTAssertTrue(r.assumptions.contains { $0.contains("assumed default ($3.50") })
    }

    func testWeightedSplitSumsToTotal() {
        let nights = [TripNight(type: .midrangeHotel, season: .peak, place: .region(.pacific)),
                      TripNight(type: .campground, place: .region(.mountain))]
        let r = TripCost.estimate(.init(days: [.init(distanceMetres: 400_000)], nights: nights,
                                        travellers: [.init(name: "A", weight: 2), .init(name: "B", weight: 1), .init(name: "C", weight: 0.5)]))
        XCTAssertEqual(r.perTraveller.map(\.low).reduce(0, +), r.total.low, accuracy: 1e-9)
        XCTAssertEqual(r.perTraveller.map(\.typical).reduce(0, +), r.total.typical, accuracy: 1e-9)
        XCTAssertEqual(r.perTraveller.map(\.high).reduce(0, +), r.total.high, accuracy: 1e-9)
        XCTAssertEqual(r.perTraveller[0].typical, r.total.typical * 2 / 3.5, accuracy: 1e-9)
        XCTAssertTrue(r.total.low <= r.total.typical && r.total.typical <= r.total.high)
    }

    func testEqualSplitByDefault() {
        let r = TripCost.estimate(.init(days: [.init(distanceMetres: 100_000)],
                                        travellers: [.init(name: "A"), .init(name: "B")]))
        XCTAssertEqual(r.perTraveller[0].typical, r.perTraveller[1].typical, accuracy: 1e-12)
        XCTAssertEqual(r.perTraveller[0].typical * 2, r.total.typical, accuracy: 1e-9)
    }

    func testZeroNights() {
        let r = TripCost.estimate(.init(days: [.init(distanceMetres: 50_000)], nights: []))
        XCTAssertTrue(r.stayPerNight.isEmpty)
        XCTAssertEqual(r.stayTotal, .zero)
        XCTAssertEqual(r.total.low, r.fuelTotal, accuracy: 1e-12)
        XCTAssertEqual(r.total.high, r.fuelTotal, accuracy: 1e-12)
        XCTAssertTrue(r.assumptions.contains { $0.contains("no nights stayed") })
    }

    func testZeroDaysAndNoTravellers() {
        let r = TripCost.estimate(.init(days: [], nights: [], travellers: []))
        XCTAssertEqual(r.total, .zero)
        XCTAssertTrue(r.perTraveller.isEmpty)
    }

    func testMissingRegionFallsBackToNationalAverage() {
        let night = TripNight(type: .budgetMotel, season: .offSeason, place: .unknown)
        let r = TripCost.estimate(.init(days: [], nights: [night]))
        let bands = StayRegion.allCases.compactMap { StayPrices.estimate(region: $0, type: .budgetMotel, season: .offSeason) }
        XCTAssertEqual(bands.count, 9)
        XCTAssertNil(r.stayPerNight[0].region)
        XCTAssertEqual(r.stayPerNight[0].band.typical, Double(bands.map(\.typical).reduce(0, +)) / 9, accuracy: 1e-9)
        XCTAssertTrue(r.assumptions.contains(TripCost.fallbackNote))
    }

    func testCoordinateResolvesRegionAndOutsideUSFallsBack() {
        let raleigh = TripCost.estimate(.init(days: [], nights: [.init(type: .campground, place: .coordinate(lat: 35.78, lon: -78.64))]))
        XCTAssertEqual(raleigh.stayPerNight[0].region, .southAtlantic)
        let paris = TripCost.estimate(.init(days: [], nights: [.init(type: .campground, place: .coordinate(lat: 48.85, lon: 2.35))]))
        XCTAssertNil(paris.stayPerNight[0].region)
        XCTAssertTrue(paris.assumptions.contains(TripCost.fallbackNote))
    }

    func testRoundingOnlyAtDisplay() {
        let r = TripCost.estimate(.init(days: [.init(distanceMetres: 12_345)]))
        XCTAssertNotEqual(r.fuelTotal, TripCostResult.displayCents(r.fuelTotal))
        XCTAssertEqual(TripCostResult.displayCents(1.005 + 0.0001), 1.01)
    }
}
