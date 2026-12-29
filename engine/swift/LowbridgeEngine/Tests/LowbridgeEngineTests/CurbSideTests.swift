import Foundation
import XCTest
@testable import LowbridgeEngine

/// "Arrive on the right side" (`options.arrive_curb_side`) on a small grid of fixture roads.
final class CurbSideTests: XCTestCase {
    /// An east-west big road with a side street parallel to it on the north, joined by three cross streets:
    ///
    ///                     8        lat 36.006
    ///                     |
    ///     5 ----- 6 ----- 7        lat 36.002
    ///     |       |       |
    ///     0 -- 1 -+- 2 -- 3 -- 4   lat 36.000, "Big Road", two-way
    ///
    /// The destination is south of the big road between 6's cross street and 7's, so it is on the right going east. From the west the plain
    /// route drives east and is already right. From node 7 (north-east) the plain route comes down to the big road and drives west, with the
    /// destination on the left; the other way goes west along the back street, down at 6 and east.
    struct Grid {
        var roadClass: UInt8 = 3
        var backTime: UInt32 = 20_000
        var signals: Set<Int> = [1, 2, 3]
        var lanes: UInt8? = nil
        var oneWay = false

        func fixture() -> Fixture {
            var f = Fixture()
            f.bbox = [-79.1, 35.9, -78.9, 36.1]
            //          0              1                 2                3                4
            f.nodes = [(36.0, -79.006), (36.0, -79.003), (36.0, -79.000), (36.0, -78.997), (36.0, -78.994),
                       (36.002, -79.003), (36.002, -79.000), (36.002, -78.997), (36.006, -78.997)]  // 5, 6, 7, 8
            if let lanes { f.attrs.append(attrRecord(lanes: lanes)) }
            func big(_ u: Int, _ v: Int) {
                let (a, b) = f.road(u, v, 20_000, name: "Big Road")
                for i in [a, b] { f.edges[i].roadClass = roadClass; if lanes != nil { f.edges[i].attr = 1 } }
            }
            big(0, 1); big(1, 2); big(2, 3); big(3, 4)
            f.road(1, 5, 15_000, name: "First")
            f.road(2, 6, 15_000, name: "Second")
            f.road(3, 7, 15_000, name: "Third"); f.road(7, 8, 30_000, name: "Third")
            f.road(5, 6, backTime, name: "Back")
            f.road(6, 7, backTime, name: "Back")
            for i in f.edges.indices { f.edges[i].lenDm = UInt32(dist(f.nodes[f.edges[i].u], f.nodes[f.edges[i].v]) * 10) }
            f.signals = signals
            return f
        }

        func engine(_ name: String = #function) throws -> Engine {
            let path = tmpPath("curb-\(name)"); try fixture().write(path)
            var p = IntersectionParams(); p.minor_road_s_per_km = 0
            return try Engine(graphPath: path, intersectionParams: p)
        }
    }

    /// South of the big road, between Second and Third.
    static let south = Coordinate(lat: 35.99982, lon: -78.9985)
    /// North of it, at the same place.
    static let north = Coordinate(lat: 36.00018, lon: -78.9985)
    /// On Third, coming down from node 8; and on the big road at the west end.
    static let northEast = Coordinate(lat: 36.0058, lon: -78.997)
    static let west = Coordinate(lat: 36.0, lon: -79.0055)

    func request(_ from: Coordinate = CurbSideTests.northEast, _ to: Coordinate = CurbSideTests.south, curb: Bool? = true) -> RouteRequest {
        var r = RouteRequest(origin: from, destination: to)
        r.options = RouteOptions()
        r.options?.arrive_curb_side = curb
        return r
    }
    func names(_ r: Route) -> [String] { r.maneuvers.map(\.street_name) }
    /// Whether the route's last leg goes east.
    func arrivesEastbound(_ r: Route) -> Bool {
        let c = r.geometry.coordinates
        return c[c.count - 1][0] > c[c.count - 2][0]
    }

    func testWithTheOptionOffNothingChanges() throws {
        let e = try Grid().engine()
        let a = try XCTUnwrap(e.route(request(curb: nil)).route), b = try XCTUnwrap(e.route(request(curb: false)).route)
        XCTAssertFalse(arrivesEastbound(a)); XCTAssertNil(a.curb); XCTAssertNil(b.curb)
        _ = e.route(request())
        let c = try XCTUnwrap(e.route(request(curb: nil)).route)
        XCTAssertEqual(a.edge_ids, c.edge_ids); XCTAssertEqual(a.duration_s, c.duration_s)
    }

    func testItComesFromTheOtherDirectionAndReportsOrdinaryTimes() throws {
        let e = try Grid().engine()
        let plain = try XCTUnwrap(e.route(request(curb: nil)).route), r = try XCTUnwrap(e.route(request()).route)
        XCTAssertTrue(arrivesEastbound(r), "\(names(r))")
        XCTAssertTrue(names(r).contains("Second"))
        let extra = try XCTUnwrap(r.curb?.extra_s)
        XCTAssertEqual(extra, r.duration_s - plain.duration_s, accuracy: 0.01)
        XCTAssertGreaterThan(extra, 0); XCTAssertLessThanOrEqual(extra, 60)
        XCTAssertEqual(r.maneuvers.reduce(0) { $0 + $1.duration_s }, r.duration_s, accuracy: 0.5)
        XCTAssertFalse(r.maneuvers.contains { $0.modifier == "uturn" })
    }

    func testARouteAlreadyOnTheRightSideIsKept() throws {
        let e = try Grid().engine()
        for (from, to) in [(Self.west, Self.south), (Self.northEast, Self.north)] {
            let plain = try XCTUnwrap(e.route(request(from, to, curb: nil)).route), r = try XCTUnwrap(e.route(request(from, to)).route)
            XCTAssertEqual(r.edge_ids, plain.edge_ids)
            XCTAssertNil(r.curb)
        }
    }

    func testAQuietStreetIsNotWorthARound() throws {
        let e = try Grid(roadClass: 6).engine()
        let r = try XCTUnwrap(e.route(request()).route)
        XCTAssertFalse(arrivesEastbound(r)); XCTAssertNil(r.curb)
    }

    func testFourLanesMakeAnyStreetWide() throws {
        let e = try Grid(roadClass: 6, lanes: 2).engine()
        let r = try XCTUnwrap(e.route(request()).route)
        XCTAssertTrue(arrivesEastbound(r)); XCTAssertNotNil(r.curb)
    }

    func testALongWayRoundIsNotTaken() throws {
        let e = try Grid(backTime: 200_000).engine()  // 3 minutes more
        let r = try XCTUnwrap(e.route(request()).route)
        XCTAssertFalse(arrivesEastbound(r)); XCTAssertNil(r.curb)
    }

    func testItNeverTradesTheCrossingForAHardLeft() throws {
        // No light at 2: the way round would turn left off Second onto the big road.
        let e = try Grid(signals: [1, 3]).engine()
        let r = try XCTUnwrap(e.route(request()).route)
        XCTAssertFalse(arrivesEastbound(r), "\(names(r))"); XCTAssertNil(r.curb)
    }

    func testCornersAndPointsOnTheRoadHaveNoSide() throws {
        let e = try Grid().engine()
        for to in [Coordinate(lat: 35.99998, lon: -78.9985), Coordinate(lat: 35.99982, lon: -78.99699)] {
            let r = try XCTUnwrap(e.route(request(Self.northEast, to)).route)
            XCTAssertNil(r.curb, "\(to)")
        }
    }

    func testLeftHandTrafficMirrorsIt() throws {
        var f = Grid().fixture()
        f.country = "GB"
        let path = tmpPath("curb-gb"); try f.write(path)
        var p = IntersectionParams(); p.minor_road_s_per_km = 0
        let e = try Engine(graphPath: path, intersectionParams: p)
        // Going west the southern destination is on the left, which is the kerb side here: the plain route is kept.
        let r = try XCTUnwrap(e.route(request()).route)
        XCTAssertFalse(arrivesEastbound(r)); XCTAssertNil(r.curb)
    }

    func testStopsArriveOnTheirSideAndTrucksIgnoreIt() throws {
        let e = try Grid().engine()
        var req = request(Self.northEast, Self.west)
        req.waypoints = [Self.south]
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertNotNil(r.curb, "\(names(r))")
        var truck = request()
        truck.vehicle = Vehicle(hgv: true)
        XCTAssertNil(e.route(truck).route?.curb)
    }

    func testTogetherWithTheOtherOptions() throws {
        let e = try Grid().engine()
        var req = request()
        req.options?.no_hard_lefts = true
        req.options?.calm = true
        let r = try XCTUnwrap(e.route(req).route)
        XCTAssertTrue(arrivesEastbound(r), "\(names(r)) \(String(describing: r.lefts)) \(String(describing: r.tradeoff))")
        XCTAssertNotNil(r.curb)
    }
}
