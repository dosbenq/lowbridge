import Foundation
import XCTest
@testable import LowbridgeEngine

/// LB-050: three disjoint corridors between S and T (100 s, 116 s, 150 s), short stubs to the two points.
final class AlternativesTests: XCTestCase {
    /// `toll`: corridors R2 (101 s, with a 1 s toll bridge) and R3 (181 s) only. Avoiding tolls, R2 still wins on search cost
    /// (101 s + 69 s penalty), and R3 is under 1.3x that but 1.8x R2's real time.
    func engine(toll: Bool = false) throws -> Engine {
        var f = Fixture(); f.bbox = [-79, 35, -78, 37]
        f.nodes = [(35.99, -78.95), (35.99, -78.949), (36.00, -78.92), (35.99, -78.92), (35.98, -78.92), (35.99, -78.89), (35.99, -78.889), (36.00, -78.919)]
        f.road(0, 1, 1_000, name: "Start"); f.road(5, 6, 1_000, name: "End")
        let corridors: [(Int, UInt32)] = toll ? [(2, 50_000), (3, 90_000)] : [(2, 50_000), (3, 58_000), (4, 75_000)]
        for (via, w) in corridors {
            f.road(1, via, w, name: "R\(via)")
            if via == 2 && toll {
                let (a, b) = f.road(2, 7, 1_000, name: "Bridge"); f.edges[a].flags = EdgeFlag.toll; f.edges[b].flags = EdgeFlag.toll
                f.road(7, 5, w - 1_000, name: "R2")
            } else { f.road(via, 5, w, name: "R\(via)") }
        }
        let p = tmpPath("alts"); try f.write(p); return try Engine(graphPath: p)
    }
    func request(_ n: Int?) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.99, lon: -78.9495), destination: Coordinate(lat: 35.99, lon: -78.8895))
        r.options = RouteOptions(intersection_costs: false)  // the exact times below are the speed-limit search's (#198)
        if let n { r.options?.alternatives = n }
        return r
    }

    func testDifferentAndNotAbsurd() throws {
        let e = try engine(), resp = e.route(request(3))
        let rs = try XCTUnwrap(resp.routes)
        XCTAssertEqual(rs.count, 2)  // the 150 s corridor is over 1.3x the best
        XCTAssertEqual(rs[0].duration_s, resp.route!.duration_s)
        XCTAssertEqual(rs[0].duration_s, 101, accuracy: 0.01)
        XCTAssertEqual(rs[1].duration_s, 117, accuracy: 0.01)
        XCTAssertTrue(rs[1].maneuvers.contains { $0.street_name == "R3" })
    }

    /// An avoid penalty on the best route must not loosen the 1.3x limit on real time.
    func testAvoidPenaltyKeepsLimit() throws {
        let e = try engine(toll: true)
        var req = request(3); req.options?.avoid_tolls = true
        let rs = try XCTUnwrap(e.route(req).routes)
        XCTAssertEqual(rs.first?.duration_s ?? 0, 101, accuracy: 0.01)
        XCTAssertEqual(rs.count, 1)
    }

    func testDefaultResponseUnchanged() throws {
        let e = try engine()
        let json = try JSONSerialization.jsonObject(with: e.route(json: JSONEncoder().encode(request(nil)))) as! [String: Any]
        XCTAssertNil(json["routes"])
        XCTAssertEqual(e.route(request(4)).error?.code, "invalid_request")
    }
}
