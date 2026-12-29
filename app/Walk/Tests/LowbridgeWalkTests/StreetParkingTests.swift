import Foundation
import XCTest
@testable import LowbridgeWalk

private func table(_ entries: [(Int64, UInt8)]) throws -> CurbTable {
    var d = Data("LBPK".utf8) + Data([1])
    func put(_ v: UInt64) {
        var v = v
        while v >= 0x80 { d.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        d.append(UInt8(v))
    }
    put(UInt64(entries.count))
    var last: Int64 = 0
    for (id, byte) in entries.sorted(by: { $0.0 < $1.0 }) { put(UInt64(id - last)); d.append(byte); last = id }
    return try CurbTable(d)
}

final class StreetParkingTests: XCTestCase {
    /// Way 1 is a home street running north from the place, way 2 a main road east to west 100 m north.
    private func town(kind: WayKind = .residential, bits: UInt16 = 0, junction: NodeBits = []) -> Town {
        var t = Town()
        let s = t.node(0, 0), j = t.node(0, 100, junction), n = t.node(0, 200), w = t.node(-150, 100), e = t.node(150, 100)
        t.way(kind, "Oak Street", [s, j, n], bits: bits)
        t.way(.primary, "Main Street", [w, j, e])
        return t
    }

    private func find(_ t: Town, _ curbs: CurbTable = CurbTable(), at: (Double, Double) = (10, 50)) throws -> StreetParkingResult {
        StreetParking.find(near: Town.point(at.0, at.1), tiles: [try WalkTile(t.tile())], curbs: curbs)
    }

    private func y(_ p: WalkPoint) -> Double { (p.lat - Town.origin.lat) * 111_320 }

    func testAHomeStreetIsLikelyAndAMainRoadIsNeverGuessed() throws {
        let r = try find(town())
        XCTAssertEqual(r.options.map(\.name), ["Oak Street"])
        XCTAssertEqual(r.options[0].evidence, .likely)
        XCTAssertEqual(r.options[0].distance_m, 10, accuracy: 1)
        XCTAssertTrue(r.hasData)
    }

    func testTheCornerIsKeptClear() throws {
        let r = try find(town(), at: (10, 100))
        let ys = r.options[0].lines.flatMap { $0 }.map(y)
        XCTAssertFalse(ys.contains { abs($0 - 100) < StreetParking.cornerSetback_m - 0.5 }, "\(ys)")
        XCTAssertGreaterThanOrEqual(abs(y(r.options[0].spot) - 100), StreetParking.cornerSetback_m - 0.5)
    }

    func testAStopSignKeepsMoreClear() throws {
        let r = try find(town(junction: .stopSign), at: (10, 100))
        XCTAssertGreaterThanOrEqual(abs(y(r.options[0].spot) - 100), StreetParking.signSetback_m - 0.5)
    }

    func testACarParkIsToldByTheNearestNamedStreet() throws {
        var t = Town()
        let a = t.node(0, 0), b = t.node(0, 200), c = t.node(60, 0), d = t.node(60, 200), e = t.node(30, 0), f = t.node(30, 200)
        t.way(.residential, "Oak Street", [a, b])
        t.way(.primary, "Main Street", [c, d])
        t.way(.service, "", [e, f])                                  // a lane with no name says nothing
        t.way(.service, "Deck Ramp", [e, f], bits: WayBits.minor.rawValue)
        t.way(.footway, "Art Walk", [e, f])
        let points = [Town.point(20, 100), Town.point(55, 100), Town.point(300, 100)]
        XCTAssertEqual(StreetParking.streetNames(by: points, tiles: [try WalkTile(t.tile())]), ["Oak Street", "Main Street", ""])
        XCTAssertEqual(StreetParking.streetNames(by: points, tiles: []), ["", "", ""])
    }

    func testAShortBlockBetweenCornersHoldsNoCar() throws {
        var t = Town()
        let a = t.node(0, 0, .stopSign), b = t.node(0, 20, .stopSign)
        t.way(.residential, "Stub Street", [a, b])
        XCTAssertEqual(try find(t).options, [])
    }

    func testBiggerStreetsAreOnlyMaybe() throws {
        XCTAssertEqual(try find(town(kind: .tertiary)).options.map(\.evidence), [.maybe])
        XCTAssertEqual(try find(town(kind: .secondary)).options, [], "never guessed")
    }

    func testBridgesAndDrivewaysAreLeftOut() throws {
        XCTAssertEqual(try find(town(bits: 1 << 5)).options, [], "bridge")
        XCTAssertEqual(try find(town(kind: .service, bits: 1 << 9)).options, [], "parking lane in a lot")
        XCTAssertEqual(try find(town(kind: .service)).options, [], "service road")
    }

    func testTheMapsOwnMarkingBeatsTheGuess() throws {
        let marked = try find(town(kind: .secondary), try table([(1, 0b0000_0101)]))
        XCTAssertEqual(marked.options.map(\.evidence), [.marked], "marked parking counts on any street")
        let barred = try find(town(), try table([(1, 0b0000_1010)]))
        XCTAssertEqual(barred.options, [])
        XCTAssertFalse(barred.barred.isEmpty, "shown so the driver does not look there")
    }

    func testWhatTheDriverShouldHearIsCarried() throws {
        // left none, right parking, paid, time limit
        let r = try find(town(), try table([(1, 0b0011_0110)]))
        XCTAssertEqual(r.options.map(\.evidence), [.marked])
        XCTAssertEqual(r.options[0].notes, [.paid, .timeLimit, .oneSideOnly])
        let oneSide = try find(town(), try table([(1, 0b0000_0010)]))
        XCTAssertEqual(oneSide.options.map(\.evidence), [.likely], "the other side says nothing")
        XCTAssertEqual(oneSide.options[0].notes, [.oneSideOnly])
    }

    func testASurerStreetIsWorthALongerWalk() throws {
        var t = Town()
        let a = t.node(20, 0), b = t.node(20, 100), c = t.node(-50, 0), d = t.node(-50, 100)
        t.way(.tertiary, "Near Street", [a, b])
        t.way(.residential, "Home Street", [c, d])
        XCTAssertEqual(try find(t, at: (0, 50)).options.map(\.name), ["Home Street", "Near Street"])
    }

    func testNoDataClaimsNothing() async throws {
        struct Empty: WalkTileSource { func tile(_ id: TileID) async throws -> Data? { nil } }
        let r = try await StreetParking.find(near: Town.origin, source: Empty())
        XCTAssertFalse(r.hasData)
        XCTAssertEqual(r.options, [])
    }

    func testLotsAreLookedUpByTheElementSearchGives() throws {
        // node 7 is a paid garage, way 7 is for customers
        let lots = LotTable(try table([(28, 5), (29, 8)]))
        XCTAssertEqual(lots["n7"]?.kind, .garage)
        XCTAssertEqual(lots["n7"]?.paid, true)
        XCTAssertEqual(lots["w7"]?.access, .customers)
        XCTAssertNil(lots["r7"])
        XCTAssertNil(lots["x7"])
        XCTAssertNil(lots["n"])
    }

    /// The shipped tables are read whole, so a bad build of either cannot ship unnoticed.
    func testTheBundledTablesLoad() {
        XCTAssertGreaterThan(CurbTable.bundled.count, 50_000)
        XCTAssertGreaterThan(LotTable.bundled.table.count, 50_000)
    }

    func testDamagedTablesThrow() throws {
        XCTAssertThrowsError(try CurbTable(Data("nope".utf8)))
        XCTAssertThrowsError(try CurbTable(Data("LBPK".utf8) + Data([1, 200])))
        XCTAssertNil(try table([(5, 1)])[4])
        XCTAssertEqual(try table([(5, 1), (900_000_000_000, 2)])[900_000_000_000]?.byte, 2)
    }
}
