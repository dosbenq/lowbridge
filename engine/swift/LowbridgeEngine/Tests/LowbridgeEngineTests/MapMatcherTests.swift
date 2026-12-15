import XCTest
@testable import LowbridgeEngine

/// LB-049. A two-way main road A-M1-M2-B running east (900 m), a two-way service road C-D 15 m north of it between
/// M1 and M2 with short connectors at both ends, and a ramp leaving M2 to the south-east.
final class MapMatcherTests: XCTestCase {
    static let lat = 35.99, north15 = 15 / 111_195.0, mPerLon = 111_195 * cos(35.99 * .pi / 180)

    func matcher() throws -> (MapMatcher, main: Set<Int>, service: Set<Int>) {
        var f = Fixture()
        let L = Self.lat, s = L + Self.north15
        f.nodes = [(L, -78.900), (L, -78.898), (L, -78.892), (L, -78.890), (s, -78.898), (s, -78.892), (L - 0.002, -78.888)]
        func dm(_ a: Int, _ b: Int) -> UInt32 {  // length in decimetres
            let (p, q) = (f.nodes[a], f.nodes[b])
            return UInt32(10 * 111_195 * hypot(p.0 - q.0, (p.1 - q.1) * cos(L * .pi / 180)))
        }
        let main = [f.road(0, 1, dm(0, 1)), f.road(1, 2, dm(1, 2)), f.road(2, 3, dm(2, 3))]
        let service = [f.road(4, 5, dm(4, 5)), f.road(1, 4, dm(1, 4)), f.road(2, 5, dm(2, 5))]
        f.edge(2, 6, dm(2, 6))  // the ramp
        let p = tmpPath("matcher"); try f.write(p)
        let ids = f.ids
        func set(_ r: [(Int, Int)]) -> Set<Int> { Set(r.flatMap { [ids[$0.0], ids[$0.1]] }) }
        return (try Engine(graphPath: p).makeMatcher(), set(main), set([service[0]]))
    }

    /// A fix `x` metres east of A and `y` metres north of the main road.
    func fix(_ t: Double, x: Double, y: Double, course: Double? = 90, speed: Double? = 15) -> GPSFix {
        GPSFix(lat: Self.lat + y / 111_195, lon: -78.900 + x / Self.mPerLon, course_deg: course, speed_mps: speed, time_s: t)
    }

    func testStaysOnMainRoadNextToServiceRoad() throws {
        // Fixes wander: 5 of every 8 are 9 m north, nearer the service road (6 m) than the main road. Nearest-edge snapping
        // jumps to the service road for those; the matcher does not, since getting there means a turn up a connector.
        let (m, main, service) = try matcher()
        var nearestOnService = 0
        for k in 0..<50 {
            let f = fix(Double(k), x: 50 + 15 * Double(k), y: k % 8 < 5 ? 9 : -2)
            if let n = m.nearest(f), service.contains(n.edge) { nearestOnService += 1 }
            let r = try XCTUnwrap(m.update(f))
            XCTAssertTrue(main.contains(r.edge), "fix \(k)")
            XCTAssertEqual(r.bearing_deg, 90, accuracy: 1)  // the eastbound edge, not its twin
        }
        XCTAssertGreaterThan(nearestOnService, 15)
        XCTAssertEqual(m.recentPath.count, m.params.window)
    }

    func testFollowsServiceRoadWhenDrivenOn() throws {
        // East on the main road, up the connector at M1, along the service road (fixes 3 m south of it), back down at M2.
        let (m, main, service) = try matcher()
        var path: [GPSFix] = (0..<12).map { fix(Double($0), x: 15 * Double($0), y: 0) }
        path.append(fix(12, x: 182, y: 8, course: 0, speed: 5))
        path += (0..<30).map { fix(Double(13 + $0), x: 200 + 12 * Double($0), y: 12) }
        let got = path.map { m.update($0)?.edge }
        XCTAssertTrue(got[0..<11].allSatisfy { main.contains($0!) })
        XCTAssertTrue(got[16...].allSatisfy { service.contains($0!) }, "\(got)")
    }

    func testHeadingPicksDirectionAndContinuityKeepsItWhenSlow() throws {
        let (m, _, _) = try matcher()
        for k in 0..<10 { XCTAssertEqual(try XCTUnwrap(m.update(fix(Double(k), x: 800 - 15 * Double(k), y: 2, course: 270))).bearing_deg, 270, accuracy: 1) }
        for k in 10..<20 {  // stopped in traffic: no course, jitter of a metre or two
            let r = try XCTUnwrap(m.update(fix(Double(k), x: 665 + Double(k % 3), y: 2, course: -1, speed: 0)))
            XCTAssertEqual(r.bearing_deg, 270, accuracy: 1)
        }
    }

    func testDropoutsAndNoRoad() throws {
        let (m, main, _) = try matcher()
        XCTAssertTrue(main.contains(try XCTUnwrap(m.update(fix(0, x: 20, y: 3))).edge))
        XCTAssertNil(m.update(fix(5, x: 400, y: 500)))  // nothing within 60 m
        XCTAssertTrue(main.contains(try XCTUnwrap(m.update(fix(20, x: 320, y: -4))).edge))  // 20 s later, 300 m on
        m.reset()
        XCTAssertTrue(m.recentPath.isEmpty)
    }

    /// #108. West road A-J, east road J-B, and a road J-N leaving J to the north-east. Turning from A onto J-N is banned
    /// (a left turn) when `ban` is set.
    func junction(ban: Bool, hgvOnly: Bool = false) throws -> (MapMatcher, jn: Int, jb: Int) {
        var f = Fixture()
        let L = Self.lat
        func at(_ x: Double, _ y: Double) -> (Double, Double) { (L + y / 111_195, -78.900 + x / Self.mPerLon) }
        f.nodes = [at(-300, 0), at(0, 0), at(300, 0), at(212, 212)]
        func dm(_ a: Int, _ b: Int) -> UInt32 {
            let (p, q) = (f.nodes[a], f.nodes[b])
            return UInt32(10 * 111_195 * hypot(p.0 - q.0, (p.1 - q.1) * cos(L * .pi / 180)))
        }
        let aj = f.road(0, 1, dm(0, 1)).0, jb = f.road(1, 2, dm(1, 2)).0, jn = f.road(1, 3, dm(1, 3)).0
        if ban { f.restrictions = [[aj, jn]]; if hgvOnly { f.hgvOnly = [0] } }
        let p = tmpPath("matcher-ban"); try f.write(p)
        let ids = f.ids
        return (try Engine(graphPath: p).makeMatcher(), ids[jn], ids[jb])
    }

    func testBannedTurnIsNotATransition() throws {
        // A car going east on A-J; the next fix is 20 m past J, 14 m north: nearer the north-east road (4 m) than the
        // east road (14 m). Without a ban the matcher follows the fix onto J-N. With the turn banned, that transition is
        // impossible and the legal one onto J-B wins (the route a car could actually have taken).
        for ban in [false, true] {
            let (m, jn, jb) = try junction(ban: ban)
            _ = try XCTUnwrap(m.update(fix(0, x: -20, y: 0)))
            let r = try XCTUnwrap(m.update(fix(1, x: 20, y: 14, course: nil, speed: nil)))
            XCTAssertEqual(r.edge, ban ? jb : jn, "ban \(ban)")
            XCTAssertEqual(m.recentPath.count, 2, "no restart: the transition was found")
        }
    }

    /// #162. A truck-only ban: the car may turn onto J-N, a truck profile may not.
    func testTruckOnlyBanAppliesToTruckProfile() throws {
        for (hgv, vehicle) in [("car", nil), ("truck-flagged-false", Vehicle(hgv: false)), ("truck", Vehicle(hgv: true))] as [(String, Vehicle?)] {
            let (m, jn, jb) = try junction(ban: true, hgvOnly: true)
            m.vehicle = vehicle
            _ = try XCTUnwrap(m.update(fix(0, x: -20, y: 0)))
            let r = try XCTUnwrap(m.update(fix(1, x: 20, y: 14, course: nil, speed: nil)))
            XCTAssertEqual(r.edge, hgv == "truck" ? jb : jn, hgv)
            XCTAssertEqual(m.recentPath.count, 2, hgv)
        }
    }
}
