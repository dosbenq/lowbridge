import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-099: which road signs the map draws ahead, and the distance to the next traffic light.
final class MapSignsTests: XCTestCase {
    func w(_ k: RoadWarning.Kind, _ at: Double) -> RoadWarning { RoadWarning(kind: k, at_m: at, location: GeoPoint(latitude: 35, longitude: -78 + at / 1e5)) }

    func testOnlyTheRouteAheadAndOnlySignKinds() {
        let ws = [w(.stop, 100), w(.signals, 900), w(.signals, 2500), w(.height, 300), w(.stop, 50)]
        let v = MapSigns.visible(ws, traveled_m: 200, laneStage: false)
        XCTAssertEqual(v.map(\.at_m), [900])  // 50 and 100 are behind; 2500 is past 2 km; clearance is not a roadside sign
    }

    func testHiddenInTheLaneStage() {
        XCTAssertTrue(MapSigns.visible([w(.stop, 100)], traveled_m: 0, laneStage: true).isEmpty)
        XCTAssertNil(MapSigns.nextSignal([w(.signals, 100)], traveled_m: 0, laneStage: true, chip: nil))
    }

    func testDeclutterKeepsTheMoreImportantSignAndCapsTheCount() {
        let close = MapSigns.visible([w(.calming, 400), w(.stop, 420)], traveled_m: 0, laneStage: false)
        XCTAssertEqual(close.map(\.kind), [.stop])
        let many = (1...20).map { w(.signals, Double($0) * 90) }
        XCTAssertEqual(MapSigns.visible(many, traveled_m: 0, laneStage: false).count, MapSigns.maxIcons)
    }

    func testNextSignalSkipsOtherKindsAndTheChipDuplicate() throws {
        let ws = [w(.stop, 80), w(.signals, 300), w(.signals, 700)]
        let n = try XCTUnwrap(MapSigns.nextSignal(ws, traveled_m: 0, laneStage: false, chip: ws[0]))
        XCTAssertEqual(n.distance_m, 300)
        XCTAssertNil(MapSigns.nextSignal(ws, traveled_m: 0, laneStage: false, chip: ws[1]), "the chip already shows this light")
        let after = try XCTUnwrap(MapSigns.nextSignal(ws, traveled_m: 0, laneStage: false, chip: ws[0]))
        XCTAssertEqual(after.warning.at_m, 300)
        XCTAssertNil(MapSigns.nextSignal([w(.signals, 1500)], traveled_m: 0, laneStage: false, chip: nil), "too far to mention")
    }
}
