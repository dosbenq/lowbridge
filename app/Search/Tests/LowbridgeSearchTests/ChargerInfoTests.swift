import XCTest
@testable import LowbridgeSearch

/// The bundled charger table: only what OpenStreetMap says, and nothing about a charger working or being free.
final class ChargerInfoTests: XCTestCase {
    func testLinesSayOnlyWhatTheDataHas() {
        let t = ChargerDirectory.parse("# header\nn1\tN250,C,J7.2\nn2\tJ\t50\nn3\tC50\t\tc\nn4\t\t\tr\nw5\t\t150\n")
        XCTAssertEqual(t["n1"]?.summary, "Tesla (NACS) 250 kW · CCS · J1772 7.2 kW")
        XCTAssertEqual(t["n2"]?.summary, "J1772 · up to 50 kW")
        XCTAssertEqual(t["n3"]?.summary, "Customers only · CCS 50 kW")
        XCTAssertEqual(t["n4"]?.access, .restricted)
        XCTAssertEqual(ChargerInfo.line(t["n4"]), "Not for public use · Plug type not listed")
        XCTAssertEqual(ChargerInfo.line(t["w5"]), "up to 150 kW · Plug type not listed")
        XCTAssertEqual(ChargerInfo.line(nil), "Plug type not listed")
    }

    func testBundledTable() {
        XCTAssertGreaterThan(ChargerDirectory.table.count, 10_000)
        XCTAssertTrue(ChargerDirectory.isRestricted(osm: "n6379816724"))
        XCTAssertFalse(ChargerDirectory.isRestricted(osm: "n14156490274"))
        XCTAssertEqual(ChargerDirectory.info(osm: "n14156490274")?.sockets.map(\.plug), [.ccs, .chademo])
        XCTAssertNil(ChargerDirectory.info(osm: "n0"))
    }
}
