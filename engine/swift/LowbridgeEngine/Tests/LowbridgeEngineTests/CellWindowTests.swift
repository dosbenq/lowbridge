import Foundation
import XCTest
@testable import LowbridgeEngine
@testable import LowbridgeHorizon

/// NAV-17: the cell window of free drive. The policy is pure; the drive tests need the US cells (`data/ww20/cells`, not in git) and are
/// skipped without them. `NAV17_OUT=<dir>` writes the drives as GPX and a report there.
final class CellWindowTests: XCTestCase {
    typealias P = CellWindowPolicy
    let z = 10

    func exists(_ t: CellTile) -> Bool { true }

    func testCarInTheMiddleOfACellHoldsOnlyThatCell() {
        let t = cellTile(lat: 41.5, lon: -88.0, zoom: z), b = P.bounds(t, zoom: z)
        let w = P().wanted(lat: (b.south + b.north) / 2, lon: (b.west + b.east) / 2, heading_deg: nil, speed_mps: 0, zoom: z, exists: exists)
        XCTAssertEqual(w, [t])
    }

    func testNearAnEdgeTheNeighbourIsWantedAndBeyondTheMarginItIsNot() {
        let t = cellTile(lat: 41.5, lon: -88.0, zoom: z), b = P.bounds(t, zoom: z), lat = (b.south + b.north) / 2
        let cos = Foundation.cos(lat * .pi / 180)
        func at(_ metres: Double) -> [CellTile] {  // metres inside the east edge
            P().wanted(lat: lat, lon: b.east - metres / (111_320 * cos), heading_deg: nil, speed_mps: 0, zoom: z, exists: exists)
        }
        XCTAssertEqual(at(2000).count, 2); XCTAssertEqual(at(2000).first, t)
        XCTAssertEqual(at(4500).count, 1)
    }

    func testSpeedWidensTheMarginAndHeadingReachesAhead() {
        let t = cellTile(lat: 41.5, lon: -88.0, zoom: z), b = P.bounds(t, zoom: z), lat = (b.south + b.north) / 2
        let lon = b.east - 3700 / (111_320 * Foundation.cos(lat * .pi / 180))
        XCTAssertEqual(P().wanted(lat: lat, lon: lon, heading_deg: nil, speed_mps: 0, zoom: z, exists: exists).count, 1)
        XCTAssertEqual(P().wanted(lat: lat, lon: lon, heading_deg: nil, speed_mps: 25, zoom: z, exists: exists).count, 2)   // 3.5 km + 25 m/s x 12 s
        XCTAssertEqual(P().wanted(lat: lat, lon: lon, heading_deg: 90, speed_mps: 2, zoom: z, exists: exists).count, 2)    // east, 9 km ahead
        XCTAssertEqual(P().wanted(lat: lat, lon: lon, heading_deg: 270, speed_mps: 2, zoom: z, exists: exists).count, 1)   // west: away
    }

    func testHeldCellStaysWhileNearAndCellsWithoutAFileAreLeftOut() {
        let t = cellTile(lat: 41.5, lon: -88.0, zoom: z), n = CellTile(t.x + 1, t.y), b = P.bounds(t, zoom: z), lat = (b.south + b.north) / 2
        let inside = b.west + 1000 / (111_320 * Foundation.cos(lat * .pi / 180))  // near the west edge, the east neighbour is far
        XCTAssertEqual(P().wanted(lat: lat, lon: b.east - 100 / 111_320, heading_deg: nil, speed_mps: 0, zoom: z, exists: { $0 != n }), [t])
        XCTAssertEqual(P().wanted(lat: lat, lon: inside, heading_deg: nil, speed_mps: 0, zoom: z, held: [t, n], exists: exists).first, t)
        XCTAssertTrue(P().wanted(lat: lat, lon: inside, heading_deg: nil, speed_mps: 0, zoom: z, held: [t, n], exists: exists).contains(n) == false)  // 25+ km away
        let p = P()
        XCTAssertFalse(p.needsRebuild(wanted: [t], held: [t, n]))   // the neighbour is no longer wanted: no rebuild for that
        XCTAssertTrue(p.needsRebuild(wanted: [t, n], held: [t]))
    }

    func testAlongACellEdgeTheWindowDoesNotSwap() {
        // a car driving north along the east edge of a cell, 1 km inside it: both cells are wanted from the first fix and stay wanted
        let t = cellTile(lat: 41.5, lon: -88.0, zoom: z), b = P.bounds(t, zoom: z), lat0 = b.south + 0.02
        let lon = b.east - 1000 / (111_320 * Foundation.cos(lat0 * .pi / 180))
        var held = Set<CellTile>(), rebuilds = 0
        for k in 0..<40 {
            let w = P().wanted(lat: lat0 + Double(k) * 0.004, lon: lon, heading_deg: 0, speed_mps: 25, zoom: z, held: held, exists: exists)
            if P().needsRebuild(wanted: w, held: held) { rebuilds += 1; held = Set(w) }
        }
        XCTAssertLessThanOrEqual(rebuilds, 3)  // the cell to the north is added once as the car nears it; the one behind is not dropped and re-added
    }

    func testCapAtMaxTiles() {
        var p = P(); p.maxTiles = 2; p.margin_m = 50_000
        let w = p.wanted(lat: 41.5, lon: -88.0, heading_deg: nil, speed_mps: 0, zoom: z, exists: exists)
        XCTAssertEqual(w.count, 2)
        XCTAssertEqual(w.first, cellTile(lat: 41.5, lon: -88.0, zoom: z))
    }
}
