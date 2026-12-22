import Foundation
import XCTest
@testable import LowbridgeEngine

/// Typical speeds by road class, place and hour (NAV-3, TypicalSpeeds.swift).
final class TypicalSpeedTests: XCTestCase {
    static let peaky: [String: DayProfile] = {
        var v = [Double](repeating: 1, count: 24)
        for h in 15...17 { v[h] = 1.3 }
        for h in [0, 1, 2, 3, 4, 22, 23] { v[h] = 0.85 }
        return ["weekday": DayProfile(street: v, freeway: v), "weekend": DayProfile(street: [Double](repeating: 1, count: 24), freeway: [Double](repeating: 1, count: 24))]
    }()

    func model(urbanAt density: Double, _ edit: (inout IntersectionParams) -> Void = { _ in }, _ name: String = #function) throws -> (IntersectionModel, [String: Int]) {
        let (f, e) = plus(ns: 2, ew: 6), path = tmpPath(name)
        try f.write(path)
        var p = IntersectionParams()
        p.urban_junctions_per_km2 = density
        p.urban_time_factor = ["primary": 1.5, "residential": 1.2]; p.rural_time_factor = ["primary": 0.9]; p.day_profile = Self.peaky
        edit(&p)
        return (IntersectionModel(try Graph(path: path), p), e.mapValues { f.ids[$0] })
    }

    func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testFactorsByClassPlaceAndTime() throws {
        let (town, id) = try model(urbanAt: 0), (country, _) = try model(urbanAt: 1000)
        func s(_ m: IntersectionModel, _ k: String, _ t: TimeOfDay = .midday) -> Double { Double(m.baseCosts(t).wt[id[k]!]) / 1000 }
        XCTAssertEqual(s(town, "0N"), 15); XCTAssertEqual(s(town, "0E"), 12)
        XCTAssertEqual(s(country, "0N"), 9); XCTAssertEqual(s(country, "0E"), 10)  // a class without a factor drives at the limit
        let pm = TimeOfDay(street: 10, freeway: 0)  // +30%
        XCTAssertEqual(s(town, "0N", pm), 19.5, accuracy: 0.001)
        XCTAssertEqual(s(country, "0N", pm), 9)  // the time of day is a town matter
        let empty = TimeOfDay(street: -20, freeway: 0)
        XCTAssertEqual(s(town, "0N", empty), 9)  // never faster than the same road outside towns: what the cells rely on
    }

    func testTimeOfDayFollowsTheClockThereAndAveragesOverTheDrive() throws {
        let (m, _) = try model(urbanAt: 0)
        func t(_ s: String, km: Double = 5, lon: Double = -79) -> Double { m.timeOfDay(at(s), lon: lon, km: km).streetFactor }
        XCTAssertEqual(t("2027-01-13T11:00:00-05:00"), 1, accuracy: 0.001)
        XCTAssertEqual(t("2027-01-13T16:30:00-05:00"), 1.3, accuracy: 0.02)
        XCTAssertEqual(t("2027-01-13T21:30:00Z"), 1.3, accuracy: 0.02)  // the same instant
        XCTAssertEqual(t("2027-01-16T16:30:00-05:00"), 1, accuracy: 0.001)  // Saturday
        XCTAssertLessThan(t("2027-01-14T02:30:00-05:00"), 0.9)
        let long = t("2027-01-13T16:30:00-05:00", km: 500)
        XCTAssertGreaterThan(long, 0.95); XCTAssertLessThan(long, 1.15)  // seven hours: mostly outside the peak
        let zones = ["America/New_York", "America/Chicago"]
        XCTAssertEqual(IntersectionModel.zone(zones, lon: -87.6, at: at("2027-07-01T12:00:00Z")).identifier, "America/Chicago")
        XCTAssertEqual(IntersectionModel.zone(zones, lon: -74, at: at("2027-07-01T12:00:00Z")).identifier, "America/New_York")
    }

    func testRouteTimeDependsOnTheDepartureAndNotOnTheClock() throws {
        let (f, _) = plus(ns: 2, ew: 2), path = tmpPath(#function)
        try f.write(path)
        var p = IntersectionParams()
        p.urban_junctions_per_km2 = 0; p.urban_time_factor = ["primary": 1.5]; p.day_profile = Self.peaky
        let eng = try Engine(graphPath: path, intersectionParams: p)
        func s(_ dep: String?) -> Double {
            var r = RouteRequest(origin: Coordinate(lat: 35.9995, lon: -79.0), destination: Coordinate(lat: 36.0005, lon: -79.0))
            r.departure_time = dep
            return eng.route(r).route?.duration_s ?? -1
        }
        let midday = s("2027-01-13T11:00:00-05:00"), pm = s("2027-01-13T16:30:00-05:00")
        XCTAssertEqual(midday, 15, accuracy: 0.1); XCTAssertEqual(pm, 19.5, accuracy: 0.3)
        XCTAssertEqual(s(nil), midday)  // no departure time: midday, whenever it is asked
        XCTAssertEqual(s("2027-01-14T02:30:00-05:00"), 12.8, accuracy: 0.4)
        XCTAssertEqual(s("2027-01-13T16:30:00-05:00"), pm)  // and again, after other tables replaced it in the cache
    }

    /// The defaults in the code are the table ml/typical/typical_speeds.py computed.
    func testShippedDefaultsAreTheComputedTable() throws {
        struct Table: Decodable { var urban_junctions_per_km2, traffic_signals_s: Double; var rural_time_factor, urban_time_factor: [String: Double]; var day_profile: [String: DayProfile] }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../ml/typical/us_typical_speeds.json").standardized
        let t = try JSONDecoder().decode(Table.self, from: Data(contentsOf: url)), p = IntersectionParams()
        XCTAssertEqual(p.urban_junctions_per_km2, t.urban_junctions_per_km2); XCTAssertEqual(p.traffic_signals_s, t.traffic_signals_s)
        for (c, v) in t.rural_time_factor { XCTAssertEqual(p.rural_time_factor[c], v, c) }
        for (c, v) in t.urban_time_factor { XCTAssertEqual(p.urban_time_factor[c], v, c) }
        XCTAssertEqual(p.day_profile, t.day_profile)
        for (c, v) in p.urban_time_factor { XCTAssertGreaterThanOrEqual(v, p.rural_time_factor[c] ?? 0, "\(c): faster in town than outside") }
    }
}

extension IntersectionParams {
    /// Speed limits as travel speeds, all day (the model before NAV-3): for tests whose expected times are about something else.
    static let atTheLimit: IntersectionParams = {
        var p = IntersectionParams()
        p.urban_time_factor = [:]; p.rural_time_factor = [:]; p.day_profile = [:]; p.traffic_signals_s = 2
        return p
    }()
    /// LB-197's constants, the defaults before NAV-3: the same time all day, slower town streets.
    static let lb197: IntersectionParams = {
        var p = atTheLimit
        p.urban_time_factor = ["tertiary": 1.15, "unclassified": 1.15, "residential": 1.25, "living_street": 1.25, "service": 1.25]; p.urban_junctions_per_km2 = 25
        return p
    }()
}
