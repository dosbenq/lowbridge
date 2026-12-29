import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class DrivenRouteTests: XCTestCase {
    func testPrefixIsTheDrivenPartOfAReplacedLine() {
        let line = [GeoPoint(latitude: 36, longitude: -78.9), GeoPoint(latitude: 36.001, longitude: -78.9), GeoPoint(latitude: 36.002, longitude: -78.9)]
        let leg = RouteTracker.meters(line[0], line[1])
        XCTAssertEqual(DrivenRoute.prefix(line, metres: 0), [])
        let p = DrivenRoute.prefix(line, metres: leg * 1.5)
        XCTAssertEqual(p.count, 3)
        XCTAssertEqual(p[2].latitude, 36.0015, accuracy: 1e-5)
        XCTAssertEqual(DrivenRoute.prefix(line, metres: leg * 9), line)
    }

    func testGrowsWithTheDriveInSteps() {
        var d = DrivenRoute()
        XCTAssertEqual(d.drawn(routeID: 1, points: 100), 0)
        d.note(routeID: 1, along_m: 127, offset_m: 4)
        XCTAssertEqual(d.drawn(routeID: 1, points: 100), 120)
        XCTAssertEqual(d.drawn(routeID: 1, points: 20_000), 120)
        d.note(routeID: 1, along_m: 79, offset_m: 4)
        XCTAssertEqual(d.drawn(routeID: 1, points: 20_000), 40)
    }

    func testAFixOffTheRouteDoesNotMoveIt() {
        var d = DrivenRoute()
        d.note(routeID: 1, along_m: 500, offset_m: 5)
        d.note(routeID: 1, along_m: 900, offset_m: 80)
        XCTAssertEqual(d.drawn(routeID: 1, points: 100), 500)
    }

    func testANewRouteStartsWithNothingDriven() {
        var d = DrivenRoute()
        d.note(routeID: 1, along_m: 500, offset_m: 5)
        XCTAssertEqual(d.drawn(routeID: 2, points: 100), 0)  // the new line is drawn before its first fix
        d.note(routeID: 2, along_m: 300, offset_m: 90)
        XCTAssertEqual(d.drawn(routeID: 2, points: 100), 0)
        d.note(routeID: 2, along_m: 30, offset_m: 5)
        XCTAssertEqual(d.drawn(routeID: 2, points: 100), 30)
    }

    func testSplit() {
        let whole = DrivenRoute.split([0...1], at: 0.25)
        XCTAssertEqual(whole.done, [0...0.25])
        XCTAssertEqual(whole.ahead, [0.25...1])
        let cut = DrivenRoute.split([0...0.4, 0.5...1], at: 0.7)  // a stretch left out for the lane path
        XCTAssertEqual(cut.done, [0...0.4, 0.5...0.7])
        XCTAssertEqual(cut.ahead, [0.7...1])
        XCTAssertEqual(DrivenRoute.split([0...1], at: 1).ahead, [])
    }

    /// Out along a street and back the same way: the distance goes on growing on the way back, so the two passes stay apart.
    func testARoadDrivenTwice() throws {
        let coords = [[-79.0, 35.0], [-78.99, 35.0], [-79.0, 35.0]]
        func m(_ type: String, _ idx: Int) -> [String: Any] {
            ["type": type, "location": ["lat": 35.0, "lon": coords[idx][0]], "geometry_index": idx, "bearing_before_deg": 0, "bearing_after_deg": 0,
             "distance_m": 0, "duration_s": 10, "street_name": "", "ref": "", "destination": "", "destination_ref": "", "exit_ref": "",
             "instruction": type, "road": "", "distance_before_m": 0]
        }
        let json: [String: Any] = ["distance_m": 1822, "duration_s": 100, "geometry": ["type": "LineString", "coordinates": coords],
                                   "snapped_origin": ["lat": 35.0, "lon": -79.0], "snapped_destination": ["lat": 35.0, "lon": -79.0],
                                   "maneuvers": [m("depart", 0), m("u_turn", 1), m("arrive", 2)], "warnings": []]
        let route = try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: json))
        let line = coords.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        let leg = RouteTracker.meters(line[0], line[1])
        var t = RouteTracker(route: route, line: line)
        var seen: [Double] = []
        for (lon, course) in [(-78.997, 90.0), (-78.993, 90), (-78.9901, 90), (-78.993, 270), (-78.997, 270)] {
            seen.append(try XCTUnwrap(t.update(GeoPoint(latitude: 35, longitude: lon), course_deg: course)).along_m)
        }
        XCTAssertEqual(seen, seen.sorted())
        XCTAssertEqual(seen[3], 2 * leg - seen[1], accuracy: 1)  // the same spot, the second time over
    }
}
