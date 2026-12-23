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

    /// Two ways from node 0 to node 3, each 2 km: a main road (secondary) of `main` seconds and a back road (unclassified) of `back` seconds.
    func choice(main: Int, back: Int, preference: Double, hgv: Bool = false, avoid: Bool = false) throws -> Route {
        var f = Fixture()
        f.nodes = [(36.0, -79.0), (36.004, -78.99), (35.996, -78.99), (36.0, -78.98)]
        for (via, s, rc) in [(1, main, UInt8(3)), (2, back, UInt8(5))] {
            for (a, b) in [(0, via), (via, 3)] { let (o, i) = f.road(a, b, UInt32(s * 500)); for e in [o, i] { f.edges[e].roadClass = rc; f.edges[e].lenDm = 10_000 } }
        }
        let path = tmpPath("minor-\(main)-\(back)-\(preference)-\(hgv)-\(avoid)"); try f.write(path)
        var p = IntersectionParams.atTheLimit
        p.minor_road_s_per_km = preference
        var r = RouteRequest(origin: Coordinate(lat: 36.0, lon: -79.0), destination: Coordinate(lat: 36.0, lon: -78.98))
        if hgv { r.vehicle = Vehicle(height_m: 4, width_m: 2.5, length_m: 15, weight_kg: 20000, hgv: true, axles: 4) }
        r.options = RouteOptions(avoid_tolls: avoid)
        return try XCTUnwrap(Engine(graphPath: path, intersectionParams: p).route(r).route)
    }

    /// A back road must save `minor_road_s_per_km` for each km of it, and the preference never shows in a time.
    func testMinorRoadPreferenceDecidesTheRouteAndNotTheTime() throws {
        XCTAssertLessThan(try choice(main: 100, back: 80, preference: 0).duration_s, 90)     // without it: the back road, 20 s faster
        let kept = try choice(main: 100, back: 80, preference: 30)                           // about 2 km of it must save about 60 s
        XCTAssertGreaterThan(kept.duration_s, 99); XCTAssertLessThan(kept.duration_s, 115)   // the main road, at its own time
        XCTAssertEqual(kept.maneuvers.reduce(0) { $0 + $1.duration_s }, kept.duration_s, accuracy: 0.2)
        let worth = try choice(main: 200, back: 80, preference: 30)                          // 120 s saved: worth it
        XCTAssertEqual(worth.duration_s, try choice(main: 200, back: 80, preference: 0).duration_s, accuracy: 0.001)  // and the penalty is not in the time
        XCTAssertLessThan(try choice(main: 100, back: 80, preference: 30, hgv: true).duration_s, 90)  // a heavy truck's route is not chosen by it
        XCTAssertGreaterThan(try choice(main: 100, back: 80, preference: 30, avoid: true).duration_s, 99)  // together with an avoid option
    }

    /// Heavy trucks: the route LB-197's costs choose, at the time NAV-3's speeds give for it.
    func testTruckRoutesAreChosenAsBeforeAndTimedWithTypicalSpeeds() throws {
        let durham = IntersectionCostTests.durham
        let new = try Engine(graphPath: durham), old = try Engine(graphPath: durham, intersectionParams: .lb197)
        let trips = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: durham).deletingLastPathComponent().appendingPathComponent("trips.json"))) as! [[String: Any]]
        var compared = 0, slower = 0
        for t in trips {
            var req = try JSONDecoder().decode(RouteRequest.self, from: JSONSerialization.data(withJSONObject: t["request"]!))
            guard req.vehicle?.hgv == true else { continue }
            for (dep, avoid) in [(nil, false), ("2027-01-13T16:30:00-05:00", false), (nil, true)] as [(String?, Bool)] {
                req.departure_time = dep; req.options = RouteOptions(avoid_highways: avoid)
                let a = new.route(req), b = old.route(req)
                XCTAssertEqual(a.status, b.status); XCTAssertEqual(a.route?.edge_ids, b.route?.edge_ids, "\(t["name"] ?? "")")
                guard let r = a.route, let q = b.route else { continue }
                XCTAssertEqual(r.maneuvers.reduce(0) { $0 + $1.duration_s }, r.duration_s, accuracy: 0.05 * Double(r.maneuvers.count) + 0.01)
                compared += 1; slower += r.duration_s > q.duration_s * 1.05 ? 1 : 0
            }
            // and with live traffic on part of the road network
            req.departure_time = nil; req.options = nil
            req.traffic = TrafficOverlay(edges: stride(from: 0, to: new.graph.edgeCount, by: 3).map { [$0, 40] }, age_s: 900)
            XCTAssertEqual(new.route(req).route?.edge_ids, old.route(req).route?.edge_ids, "traffic, \(t["name"] ?? "")")
        }
        XCTAssertGreaterThan(compared, 45); XCTAssertGreaterThan(slower, 40)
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
        p.minor_road_s_per_km = 0
        return p
    }()
    /// LB-197's constants, the defaults before NAV-3: the same time all day, slower town streets.
    static let lb197: IntersectionParams = {
        var p = atTheLimit
        p.urban_time_factor = ["tertiary": 1.15, "unclassified": 1.15, "residential": 1.25, "living_street": 1.25, "service": 1.25]; p.urban_junctions_per_km2 = 25
        return p
    }()
}
