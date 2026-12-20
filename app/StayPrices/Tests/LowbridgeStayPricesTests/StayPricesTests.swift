import XCTest
@testable import LowbridgeStayPrices

final class StayPricesTests: XCTestCase {
    private func day(_ y: Int, _ m: Int, _ d: Int) -> StayDay {
        guard let v = StayDay(year: y, month: m, day: d) else { XCTFail("bad test day"); fatalError() }
        return v
    }

    private var dates: StayDates {
        StayDates(checkIn: day(2027, 6, 1), checkOut: day(2027, 6, 4))!
    }

    // MARK: lookup

    func testTableLoadsAllNinetyRecords() {
        XCTAssertEqual(StayPrices.table.count, StayRegion.allCases.count * StayType.allCases.count * StaySeason.allCases.count)
        XCTAssertEqual(StayPrices.table.count, 90)
    }

    func testEveryRegionTypeSeasonHasAnEstimate() {
        for r in StayRegion.allCases {
            for t in StayType.allCases {
                for s in StaySeason.allCases {
                    XCTAssertNotNil(StayPrices.estimate(region: r, type: t, season: s), "\(r) \(t) \(s)")
                }
            }
        }
    }

    func testEstimateReturnsExpectedRoundedValue() {
        // Baseline campground off-season typical is 35; West South Central factor is 0.85 -> 29.75 -> 30.
        let b = StayPrices.estimate(region: .westSouthCentral, type: .campground, season: .offSeason)
        XCTAssertEqual(b?.typical, 30)
        XCTAssertEqual(b?.region, .westSouthCentral)
        XCTAssertEqual(b?.type, .campground)
        XCTAssertEqual(b?.season, .offSeason)
    }

    func testPeakIsNotCheaperThanOffSeasonTypical() {
        for r in StayRegion.allCases {
            for t in StayType.allCases {
                let off = StayPrices.estimate(region: r, type: t, season: .offSeason)!
                let peak = StayPrices.estimate(region: r, type: t, season: .peak)!
                XCTAssertGreaterThanOrEqual(peak.typical, off.typical, "\(r) \(t)")
            }
        }
    }

    // MARK: bands and estimate flags

    func testBandOrderingLowTypicalHigh() {
        for r in StayRegion.allCases {
            for t in StayType.allCases {
                for s in StaySeason.allCases {
                    let band = StayPrices.estimate(region: r, type: t, season: s)!
                    XCTAssertTrue(band.isOrdered, "\(r) \(t) \(s): \(band.low) \(band.typical) \(band.high)")
                    XCTAssertLessThanOrEqual(band.low, band.typical)
                    XCTAssertLessThanOrEqual(band.typical, band.high)
                    XCTAssertGreaterThan(band.low, 0)
                }
            }
        }
    }

    func testEveryRecordIsMarkedAsEstimateWithSourceNote() {
        for band in StayPrices.table.values {
            XCTAssertTrue(band.isEstimate)
            XCTAssertEqual(band.source, "rough estimate, not live prices")
            XCTAssertEqual(band.currency, "USD")
        }
    }

    func testDecodingRejectsRecordNotMarkedAsEstimate() {
        let json = """
        {"region":"pacific","type":"campground","season":"peak","low":1,"typical":2,"high":3,
         "currency":"USD","isEstimate":false,"source":"live"}
        """.data(using: .utf8)!
        XCTAssertThrowsError(try JSONDecoder().decode(StayPriceBand.self, from: json))
    }

    func testBundledFileHasSchemaAndEstimateFlagOnEveryRecord() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "stayprices", withExtension: "json"))
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        XCTAssertEqual(obj?["schema"] as? String, "lowbridge.stayprices.v1")
        let records = try XCTUnwrap(obj?["records"] as? [[String: Any]])
        XCTAssertEqual(records.count, 90)
        for rec in records {
            XCTAssertEqual(rec["isEstimate"] as? Bool, true)
            XCTAssertEqual(rec["source"] as? String, "rough estimate, not live prices")
        }
    }

    // MARK: coordinate to region

    func testRegionForCities() {
        XCTAssertEqual(StayPrices.region(forLat: 42.36, lon: -71.06), .newEngland)         // Boston
        XCTAssertEqual(StayPrices.region(forLat: 40.71, lon: -74.01), .middleAtlantic)     // New York
        XCTAssertEqual(StayPrices.region(forLat: 41.88, lon: -87.63), .eastNorthCentral)   // Chicago
        XCTAssertEqual(StayPrices.region(forLat: 44.98, lon: -93.27), .westNorthCentral)   // Minneapolis
        XCTAssertEqual(StayPrices.region(forLat: 35.78, lon: -78.64), .southAtlantic)      // Raleigh
        XCTAssertEqual(StayPrices.region(forLat: 36.16, lon: -86.78), .eastSouthCentral)   // Nashville
        XCTAssertEqual(StayPrices.region(forLat: 32.78, lon: -96.80), .westSouthCentral)   // Dallas
        XCTAssertEqual(StayPrices.region(forLat: 39.74, lon: -104.99), .mountain)          // Denver
        XCTAssertEqual(StayPrices.region(forLat: 47.61, lon: -122.33), .pacific)           // Seattle
        XCTAssertEqual(StayPrices.region(forLat: 61.22, lon: -149.90), .pacific)           // Anchorage
        XCTAssertEqual(StayPrices.region(forLat: 21.31, lon: -157.86), .pacific)           // Honolulu
    }

    func testRegionIsNilOutsideTheUS() {
        XCTAssertNil(StayPrices.region(forLat: 51.5, lon: -0.13))   // London
        XCTAssertNil(StayPrices.region(forLat: 0, lon: 0))
        XCTAssertNil(StayPrices.region(forLat: .nan, lon: -90))
        XCTAssertNil(StayPrices.region(forLat: 91, lon: -90))
        XCTAssertNil(StayPrices.region(forLat: 40, lon: 200))
    }

    // MARK: URL encoding

    func testEncodeUsesPercentEncodingForSpacesAndReserved() {
        XCTAssertEqual(BookingLinks.encode("Lake Tahoe, CA & NV"), "Lake%20Tahoe%2C%20CA%20%26%20NV")
        XCTAssertEqual(BookingLinks.encode("a-b._~Z9"), "a-b._~Z9")
        XCTAssertEqual(BookingLinks.encode("café/?#"), "caf%C3%A9%2F%3F%23")
    }

    func testNamedBookingLinkEncodesPlaceAndDates() throws {
        let url = try XCTUnwrap(BookingLinks.url(for: .booking, place: .name("Lake Tahoe, CA & NV"), dates: dates))
        let s = url.absoluteString
        XCTAssertTrue(s.hasPrefix("https://www.booking.com/searchresults.html?"), s)
        XCTAssertTrue(s.contains("ss=Lake%20Tahoe%2C%20CA%20%26%20NV"), s)
        XCTAssertTrue(s.contains("checkin=2027-06-01"), s)
        XCTAssertTrue(s.contains("checkout=2027-06-04"), s)
        XCTAssertFalse(s.contains(" "))
    }

    func testCoordinateLinksCarryLatLon() throws {
        let url = try XCTUnwrap(BookingLinks.url(for: .booking, place: .coordinate(lat: 35.78, lon: -78.64), dates: dates))
        XCTAssertTrue(url.absoluteString.contains("latitude=35.78000"))
        XCTAssertTrue(url.absoluteString.contains("longitude=-78.64000"))
        let hotels = try XCTUnwrap(BookingLinks.url(for: .hotels, place: .coordinate(lat: 35.78, lon: -78.64), dates: dates))
        XCTAssertTrue(hotels.absoluteString.contains("latLong=35.78000%2C-78.64000"))
        XCTAssertTrue(hotels.absoluteString.contains("startDate=2027-06-01"))
    }

    func testEveryProviderUsesItsHostAndHasNoAffiliateParameter() {
        let links = BookingLinks.all(place: .name("Asheville"), dates: dates)
        XCTAssertEqual(links.count, BookingProvider.allCases.count)
        for (provider, url) in links {
            XCTAssertEqual(url.host, provider.host)
            XCTAssertEqual(url.scheme, "https")
            let s = url.absoluteString.lowercased()
            XCTAssertFalse(s.contains("aid="), s)
            XCTAssertFalse(s.contains("affiliate"), s)
            XCTAssertFalse(s.contains(" "), s)
        }
    }

    func testInvalidPlacesGiveNoLink() {
        XCTAssertNil(BookingLinks.url(for: .airbnb, place: .name("   "), dates: dates))
        XCTAssertNil(BookingLinks.url(for: .airbnb, place: .coordinate(lat: 91, lon: 0), dates: dates))
        XCTAssertNil(BookingLinks.url(for: .airbnb, place: .coordinate(lat: .nan, lon: 0), dates: dates))
    }

    // MARK: dates

    func testStayDayRejectsImpossibleDates() {
        XCTAssertNotNil(StayDay(year: 2028, month: 2, day: 29))
        XCTAssertNil(StayDay(year: 2027, month: 2, day: 29))
        XCTAssertNil(StayDay(year: 2027, month: 13, day: 1))
        XCTAssertNil(StayDay(year: 2027, month: 4, day: 31))
        XCTAssertEqual(day(2027, 1, 5).iso, "2027-01-05")
    }

    func testStayDatesNeedCheckOutAfterCheckIn() {
        XCTAssertNil(StayDates(checkIn: day(2027, 6, 1), checkOut: day(2027, 6, 1)))
        XCTAssertNil(StayDates(checkIn: day(2027, 6, 2), checkOut: day(2027, 6, 1)))
        XCTAssertNotNil(StayDates(checkIn: day(2027, 12, 31), checkOut: day(2028, 1, 1)))
    }
}
