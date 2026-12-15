import Foundation
import XCTest
@testable import LowbridgeEngine

/// LB-050: three disjoint corridors between S and T (100 s, 116 s, 150 s), short stubs to the two points.
final class AlternativesTests: XCTestCase {
    func engine() throws -> Engine {
        var f = Fixture(); f.bbox = [-79, 35, -78, 37]
        f.nodes = [(35.99, -78.95), (35.99, -78.949), (36.00, -78.92), (35.99, -78.92), (35.98, -78.92), (35.99, -78.89), (35.99, -78.889)]
        f.road(0, 1, 1_000, name: "Start"); f.road(5, 6, 1_000, name: "End")
        for (via, w) in [(2, 50_000), (3, 58_000), (4, 75_000)] as [(Int, UInt32)] { f.road(1, via, w, name: "R\(via)"); f.road(via, 5, w, name: "R\(via)") }
        let p = tmpPath("alts"); try f.write(p); return try Engine(graphPath: p)
    }
    func request(_ n: Int?) -> RouteRequest {
        var r = RouteRequest(origin: Coordinate(lat: 35.99, lon: -78.9495), destination: Coordinate(lat: 35.99, lon: -78.8895))
        if let n { r.options = RouteOptions(); r.options?.alternatives = n }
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

    func testDefaultResponseUnchanged() throws {
        let e = try engine()
        let json = try JSONSerialization.jsonObject(with: e.route(json: JSONEncoder().encode(request(nil)))) as! [String: Any]
        XCTAssertNil(json["routes"])
        XCTAssertEqual(e.route(request(4)).error?.code, "invalid_request")
    }
}
