import Foundation
import XCTest
@testable import LowbridgeEngine

/// Diamond 0 -> 3: top path over two motorway-class roads (60 s each leg, signal at node 1),
/// bottom path over two residential roads (50 s each leg). Speed limits favour the bottom (100 s vs 120 s).
func diamond() -> Fixture {
    var f = Fixture()
    f.nodes = [(35.990, -78.900), (35.991, -78.899), (35.989, -78.899), (35.990, -78.898)]
    f.bbox = [-79, 35, -78, 37]
    f.signals = [1]
    for (u, v, w, rc) in [(0, 1, 60_000, 0), (1, 3, 60_000, 0), (0, 2, 50_000, 6), (2, 3, 50_000, 6)] {
        let (a, b) = f.road(u, v, UInt32(w)); f.edges[a].roadClass = UInt8(rc); f.edges[b].roadClass = UInt8(rc)
    }
    return f
}

func speedsFile(_ name: String = #function) throws -> String {
    func table(_ m: Double, _ l: Double) -> String { "{\"motorway\": \(m), \"local\": \(l)}" }
    let json = """
    {"version": 1, "classes": {"motorway": ["motorway", "motorway_link"], "local": ["unclassified", "residential", "road"]},
     "bands_local_time": {"hours": {"night": [0, 7], "am_peak": [7, 10], "midday": [10, 16], "pm_peak": [16, 20], "evening": [20, 24]}},
     "all_day": {"trip_constant_s": 150, "signal_penalty_s": 10, "factor": \(table(0.5, 2))},
     "by_band": {"trip_constant_s": 100, "signal_penalty_s": 10,
       "factor": {"weekday_midday": \(table(0.4, 2)), "weekday_night": \(table(0.3, 2)), "weekend_evening": \(table(0.4, 2))},
       "train_trips_with_30s_on_class": {"weekday_midday": {"motorway": 5000, "local": 5000},
                                         "weekday_night": {"motorway": 10, "local": 5000},
                                         "weekend_evening": {"motorway": 5000, "local": 5000}}}}
    """
    let p = tmpPath(name) + ".json"; try json.write(toFile: p, atomically: true, encoding: .utf8); return p
}

final class CostModelTests: XCTestCase {
    func engine(speeds: String?, _ name: String = #function) throws -> Engine {
        let p = tmpPath(name); try diamond().write(p); return try Engine(graphPath: p, speedsPath: speeds, intersectionParams: .atTheLimit)
    }
    func request(_ model: String?, depart: String = "2026-12-15T12:00:00-05:00") -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.990, lon: -78.900), destination: Coordinate(lat: 35.990, lon: -78.898))
        r.departure_time = depart
        r.options = RouteOptions(cost_model: model)
        return r
    }

    func testBandFromDepartureInGraphTimezone() throws {
        let e = try engine(speeds: try speedsFile()), m = try XCTUnwrap(e.model)
        let iso = ISO8601DateFormatter()
        XCTAssertEqual(m.bandName(iso.date(from: "2026-12-15T12:00:00-05:00")), "weekday_midday")   // Tuesday
        XCTAssertEqual(m.bandName(iso.date(from: "2026-12-20T03:00:00Z")), "weekend_evening")        // Saturday 22:00 New York
        XCTAssertEqual(m.bandName(iso.date(from: "2026-12-15T07:00:00-05:00")), "weekday_am_peak")   // boundary belongs to the later band
    }

    func testLearnedCostsChangeRouteAndDuration() throws {
        let e = try engine(speeds: try speedsFile())
        let base = e.route(request("speed_limit"))
        XCTAssertEqual(base.route?.duration_s ?? 0, 100, accuracy: 0.01)
        XCTAssertEqual(base.meta.cost_model, "base")
        let l = e.route(request("learned"))
        // Top path: 60 * 0.4 + 10 s signal at node 1, then 60 * 0.4; plus the band's 100 s trip constant.
        XCTAssertEqual(l.route?.duration_s ?? 0, 158, accuracy: 0.01, "\(String(describing: l.error))")
        XCTAssertEqual(l.meta.cost_model, "learned")
        XCTAssertNotEqual(l.route?.geometry.coordinates, base.route?.geometry.coordinates)
        XCTAssertEqual(e.route(request(nil)).route?.duration_s ?? 0, 100, accuracy: 0.01)  // default stays speed limit
    }

    func testLowCountCellFallsBackToAllDay() throws {
        let e = try engine(speeds: try speedsFile())
        // weekday_night has 10 motorway trips: the all-day 0.5 is used, not the band's 0.3. 30 + 10 + 30 + 100.
        let l = e.route(request("learned", depart: "2026-12-15T03:00:00-05:00"))
        XCTAssertEqual(l.route?.duration_s ?? 0, 170, accuracy: 0.01)
        XCTAssertEqual(e.model?.fallbackCells, 1)
    }

    func testMissingOrBrokenFileFallsBackToSpeedLimits() throws {
        let broken = tmpPath("broken") + ".json"; try "{}".write(toFile: broken, atomically: true, encoding: .utf8)
        for speeds in [nil, "/nonexistent/speeds.json", broken] {
            let r = try engine(speeds: speeds).route(request("learned"))
            XCTAssertEqual(r.status, "ok")
            XCTAssertEqual(r.route?.duration_s ?? 0, 100, accuracy: 0.01)
            XCTAssertEqual(r.meta.cost_model, "base")
            XCTAssertEqual(r.route?.warnings.map(\.code), ["cost_model_fallback"])
        }
    }

    func testUnknownCostModelRejectedAndSearchDeterministic() throws {
        let e = try engine(speeds: try speedsFile())
        XCTAssertEqual(e.route(request("traffic")).error?.code, "unsupported_option")
        let a = e.route(request("learned")), b = e.route(request("learned"))
        XCTAssertEqual(a.route?.geometry.coordinates, b.route?.geometry.coordinates)
        XCTAssertEqual(a.route?.duration_s, b.route?.duration_s)
    }
}
