import Foundation
import XCTest
@testable import LowbridgeEngine

/// grid() Row 0: edges 0 (0->1), 1 (1->0), 2 (1->2), 3 (2->1), 1000 m each. The route below runs east along Row 0
/// from 10% into edge 0 to 90% into edge 2: 900 m on each edge.
final class SignsTests: XCTestCase {
    let o = Coordinate(lat: 35.99, lon: -78.8999), d = Coordinate(lat: 35.99, lon: -78.8981)

    func go(_ f: Fixture, _ v: Vehicle? = nil, at t: String = "2026-12-15T07:30:00-05:00") throws -> Route {
        let p = tmpPath("signs"); try f.write(p)
        var r = RouteRequest(origin: o, destination: d); r.vehicle = v; r.departure_time = t
        return try XCTUnwrap(Engine(graphPath: p).route(r).route)
    }

    /// Row 0 tagged 35 mph; edge 2 also `maxspeed:conditional=25 mph @ (Mo-Fr 07:00-09:00)`.
    func speeds(minor: UInt16 = 2, mphBit: Bool = true) -> Fixture {
        var f = grid(); f.minor = minor
        for i in 0...3 { f.edges[i].flags = 0x80 | (mphBit ? 0x800 : 0); f.edges[i].speedKmh = 56 }
        var c = condRecord(key: 7, value: 40, weekMask: 0); c[20] = 1  // value in km/h, unit byte: mph
        f.conds = [c]; f.weekMasks = [weekdayMask(28, 36)]
        f.attrs.append(attrRecord(condFirst: 0, condCount: 1)); f.edges[2].attr = 1; f.edges[2].flags |= 0x200
        return f
    }

    func testSpeedLimitsWithConditional() throws {
        let peak = try go(speeds()).speed_limits!
        XCTAssertEqual(peak.map { [$0.from_m, $0.to_m] }, [[0, 900], [900, 1800]])
        XCTAssertEqual(peak.map { "\($0.value) \($0.unit) \($0.source)" }, ["35 mph maxspeed", "25 mph maxspeed:conditional"])
        XCTAssertEqual(peak[1].conditions, [SpeedCondition(value: 25, unit: "mph", when: "", active: true)])
        let later = try go(speeds(), at: "2026-12-15T10:00:00-05:00").speed_limits!
        XCTAssertEqual(later.map { "\($0.value) \($0.source) \($0.conditions.first?.active as Any)" },
                       ["35 maxspeed nil", "35 maxspeed Optional(false)"])
        // Plain 35 mph road: one range. Untagged edges give none.
        var f = speeds(); f.edges[2].attr = 0; f.edges[2].flags = 0x880
        XCTAssertEqual(try go(f).speed_limits!.map { [$0.from_m, $0.to_m] }, [[0, 1800]])
        for i in 0...3 { f.edges[i].flags = 0 }
        XCTAssertEqual(try go(f).speed_limits!.count, 0)
    }

    func testSpeedUnitBeforeV12FollowsCountry() throws {
        XCTAssertEqual(try go(speeds(minor: 1, mphBit: false)).speed_limits!.first?.unit, "mph")  // US file, no unit bit
        var de = speeds(minor: 1, mphBit: true); de.country = "DE"
        XCTAssertEqual(try go(de).speed_limits!.first.map { "\($0.value) \($0.unit)" }, "56 km/h")
        XCTAssertEqual(try go(speeds(minor: 2, mphBit: false)).speed_limits!.first?.unit, "km/h")  // 1.2: the bit decides
    }

    func testRoadFeaturesAlongTheRoute() throws {
        var f = grid(); f.minor = 2
        f.features = [(0, 0.05, 1, 1, ""),                 // stop behind the origin: not on the route
                      (0, 0.5, 1, 1, ""), (1, 0.5, 1, 1, ""),  // stop for eastbound traffic; the westbound one is not ours
                      (0, 1.0, 2, 0, ""),                  // untagged give-way at node 1, equal roads: shown as unknown
                      (2, 0.3, 1, 0, ""),                  // untagged stop in the half nearer the start: not ours
                      (2, 0.7, 6, 0, "animal_crossing"), (2, 0.8, 4, 2, "full"),
                      (2, 1.0, 3, 2, "")]                  // signals at node 2, past the destination
        let r = try go(f)
        XCTAssertEqual(r.road_features!.map { "\($0.type) \($0.distance_m) \($0.applies_to) \($0.detail)" },
                       ["stop 400.0 this_direction ", "give_way 900.0 unknown ", "hazard 1600.0 unknown animal_crossing",
                        "level_crossing 1700.0 all full"])
        XCTAssertEqual(r.road_features![0].location.lon, -78.8995, accuracy: 1e-6)
        // Row 0 a primary road crossing residential Col 1: the untagged give-way belongs to Col 1.
        for i in f.edges.indices { f.edges[i].way = UInt64(i / 2 + 1); f.edges[i].roadClass = i < 4 ? 2 : 6 }
        XCTAssertFalse(try go(f).road_features!.contains { $0.type == "give_way" })
        // A 1.0 file has no FEATURES section: the route still works, with no features.
        f.features = []; f.minor = 0
        XCTAssertEqual(try go(f).road_features!.count, 0)
    }

    func testVehicleLimitsOnTheRoute() throws {
        var f = grid(); f.attrs.append(attrRecord(height: 400, weight: 2000))
        for i in [2, 3] { f.edges[i].attr = 1; f.edges[i].flags = 0x100 }
        let tall = try go(f, Vehicle(height_m: 3.5)).road_features!
        XCTAssertEqual(tall.map { "\($0.type) \($0.distance_m) \($0.length_m) \($0.value!) \($0.unit!)" }, ["maxheight 900.0 900.0 4.0 m"])
        XCTAssertEqual(try go(f).road_features!.count, 0)                       // a car: no limits listed
        XCTAssertEqual(try go(f, Vehicle(height_m: 3.5, weight_kg: 5000, hgv: true)).route_types(), ["maxheight", "maxweight"])  // hgv: every limit
    }

    func testJSONHasTheNewFields() throws {
        let p = tmpPath("signs"); try speeds().write(p)
        let req = #"{"origin":{"lat":35.99,"lon":-78.8999},"destination":{"lat":35.99,"lon":-78.8981},"departure_time":"2026-12-15T07:30:00-05:00"}"#
        let s = String(decoding: try Engine(graphPath: p).route(json: Data(req.utf8)), as: UTF8.self)
        XCTAssertTrue(s.contains(#""road_features":[]"#) && s.contains(#""speed_limits":[{"conditions":[],"from_m":0,"source":"maxspeed","to_m":900,"unit":"mph","value":35}"#), s)
    }
}

extension Route { func route_types() -> [String] { road_features!.map(\.type) } }
