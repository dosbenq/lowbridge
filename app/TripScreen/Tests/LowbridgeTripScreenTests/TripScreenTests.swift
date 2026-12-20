import XCTest
import LowbridgeTripDays
import LowbridgeTripModel
@testable import LowbridgeTripScreen

final class TripScreenTests: XCTestCase {
    private func stop(_ id: String, _ kind: StopKind, lat: Double, lon: Double, nights: Int? = nil) -> Stop {
        Stop(id: id, name: id.uppercased(), lat: lat, lon: lon, kind: kind, stayNights: nights)
    }
    private func leg(_ a: Stop, _ b: Stop, hours: Double, km: Double) -> Leg {
        Leg(from: a, to: b, polyline: [TripPoint(lat: a.lat, lon: a.lon), TripPoint(lat: b.lat, lon: b.lon)], distanceM: km * 1000, durationS: hours * 3600)
    }
    /// Raleigh -> Hickory (4 h, day 1) -> Asheville (stop, 2 h) -> Cherokee (7 h, day 2, over a 6 h limit).
    private func trip(startDate: String? = "2027-05-01", travellers: [Traveller] = [], vehicle: Vehicle? = nil, endNights: Int? = nil) -> Trip {
        let a = stop("a", .start, lat: 35.78, lon: -78.64), b = stop("b", .waypoint, lat: 35.73, lon: -81.34)
        let c = stop("c", .overnight, lat: 35.60, lon: -82.55), d = stop("d", .end, lat: 35.48, lon: -83.31, nights: endNights)
        return Trip(id: "t", name: "Mountains", startDate: startDate, group: Group(travellers: travellers, vehicle: vehicle), days: [
            Day(index: 0, date: startDate, legs: [leg(a, b, hours: 4, km: 330), leg(b, c, hours: 2, km: 100)]),
            Day(index: 1, legs: [leg(c, d, hours: 7, km: 90)]),
        ])
    }

    func testDaysAreGroupedWithDriveTimeAndOverLimit() {
        let m = TripScreenModel(trip: trip())
        XCTAssertEqual(m.days.count, 2)
        XCTAssertEqual(m.days[0].driveText, "6 h")
        XCTAssertFalse(m.days[0].overLimit)  // exactly the limit is fine
        XCTAssertEqual(m.days[1].driveText, "7 h")
        XCTAssertTrue(m.days[1].overLimit)
        XCTAssertEqual(m.overLimitDays.map(\.number), [2])
        XCTAssertEqual(m.days[0].distanceText, "267 mi")
    }

    func testPerDayLimitOverride() {
        let o = TripScreenOptions(limits: DaySplitOptions(maxDriveHours: 6, maxDriveHoursPerDay: [0: 5, 1: 8]))
        let m = TripScreenModel(trip: trip(), options: o)
        XCTAssertEqual(m.days.map(\.overLimit), [true, false])
        XCTAssertEqual(m.days[0].limitText, "5 h")
    }

    func testSharedStopIsListedOnce() {
        let m = TripScreenModel(trip: trip())
        XCTAssertEqual(m.days[0].stops.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(m.days[1].stops.map(\.id), ["c", "d"])
        XCTAssertEqual(m.days[0].stops.last?.nights, 1)  // nil stay_nights mid-trip: one night
        XCTAssertEqual(m.days[1].stops.last?.nights, 0)  // and none after the last day
    }

    func testPolylineJoinsLegsAndBounds() {
        let m = TripScreenModel(trip: trip())
        XCTAssertEqual(m.days[0].polyline.count, 4)
        XCTAssertEqual(m.bounds?.south, 35.48)
        XCTAssertEqual(m.bounds?.east, -78.64)
    }

    func testColoursAreDistinctPerDayAndCycle() {
        let names = (0..<DayPalette.colours.count).map { DayPalette.colour(forDay: $0).name }
        XCTAssertEqual(Set(names).count, DayPalette.colours.count)
        XCTAssertEqual(DayPalette.colour(forDay: DayPalette.colours.count), DayPalette.colour(forDay: 0))
        XCTAssertEqual(Set(DayPalette.colours.map(\.lightHex)).count, DayPalette.colours.count)
    }

    func testWhiteNumeralOnEveryBadgeColourMeets4_5() {
        for c in DayPalette.colours { XCTAssertGreaterThanOrEqual(DayPalette.contrastWithWhite(hex: c.lightHex), 4.5, c.name) }
    }

    func testCostBarHasFuelStaysAndSplit() {
        let m = TripScreenModel(trip: trip(travellers: [Traveller(id: "1", name: "Sam"), Traveller(id: "2", name: "Kim", shareWeight: 3)]))
        XCTAssertEqual(m.cost.segments.map(\.label), ["Fuel", "Stays"])
        XCTAssertEqual(m.cost.segments.reduce(0) { $0 + $1.fraction }, 1, accuracy: 1e-9)
        XCTAssertGreaterThan(m.cost.segments[1].usd, 0)  // one night after day 1
        XCTAssertEqual(m.cost.perPerson.map(\.name), ["Sam", "Kim"])
        XCTAssertTrue(m.cost.note.contains("Estimate"))
        XCTAssertTrue(m.cost.assumptions.contains { $0.contains("assumed default") })  // no vehicle saved
    }

    func testNoTravellersAndNoStartDateAreExplained() {
        let m = TripScreenModel(trip: trip(startDate: nil))
        XCTAssertEqual(m.cost.perPerson.map(\.name), ["You"])
        XCTAssertTrue(m.cost.assumptions.contains { $0.contains("no travellers") })
        XCTAssertTrue(m.cost.assumptions.contains { $0.contains("off-season") })
    }

    func testPeakSeasonCostsMoreThanOffSeason() {
        let peak = TripScreenModel(trip: trip(startDate: "2027-07-10")).cost.segments[1].usd
        let off = TripScreenModel(trip: trip(startDate: "2027-02-10")).cost.segments[1].usd
        XCTAssertGreaterThan(peak, off)
    }

    func testStayNightsCountAndOwnVehicleIsNotAssumed() {
        let v = Vehicle(fuelEconomy: .mpg(40), fuelType: .gasoline)
        let one = TripScreenModel(trip: trip(vehicle: v))
        let three = TripScreenModel(trip: trip(vehicle: v, endNights: 2))
        XCTAssertGreaterThan(three.cost.segments[1].usd, one.cost.segments[1].usd)
        XCTAssertFalse(one.cost.assumptions.contains { $0.contains("fuel economy is an assumed") })
        XCTAssertLessThan(one.cost.segments[0].usd, TripScreenModel(trip: trip()).cost.segments[0].usd)  // 40 mpg beats the 25 mpg default
    }

    func testFormatting() {
        XCTAssertEqual(TripFormat.duration(seconds: 19_200), "5 h 20 min")
        XCTAssertEqual(TripFormat.duration(seconds: 2_700), "45 min")
        XCTAssertEqual(TripFormat.duration(seconds: -5), "0 min")
        XCTAssertEqual(TripFormat.dollars(1_234_567.4), "$1,234,567")
        XCTAssertEqual(TripFormat.dollars(999.6), "$1,000")
        XCTAssertEqual(TripFormat.dollarRange(low: 400, high: 400.2), "$400")
        XCTAssertEqual(TripFormat.dollarRange(low: 400, high: 610), "$400 to $610")
    }
}
