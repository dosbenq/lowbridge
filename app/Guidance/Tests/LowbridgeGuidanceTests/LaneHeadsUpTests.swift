import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class LaneHeadsUpTests: XCTestCase {
    private func moment(_ index: Int, start: Double = 805) throws -> LaneMoment {
        let json = """
        {"maneuver_index":\(index),"kind":"exit","location":{"lat":36.0,"lon":-78.9},"road":"W Chapel Hill St","exit_ref":"4A",
         "lane_count":3,"target_lanes":[2],"side":"right","start_before_m":\(start),"chained_to_previous":false,"phrase":"right lane from 0.5 mi"}
        """
        return try JSONDecoder().decode(LaneMoment.self, from: Data(json.utf8))
    }

    // maneuvers 0...4; distance_before_m: depart 0, then 1000, 2000, 500, 3000
    private let before = [0.0, 1000, 2000, 500, 3000]

    func testFarMomentIsAHeadsUpWithTheSummedDistance() throws {
        let h = try XCTUnwrap(LaneHeadsUp.next(moments: [moment(3)], distanceBefore: before, step: 1, toStep_m: 400))
        XCTAssertEqual(h.distance_m, 400 + 2000 + 500)
        XCTAssertEqual(h.number, 1)
        XCTAssertFalse(h.inStage)
    }

    func testInsideTheWindowIsTheLaneStage() throws {
        let h = try XCTUnwrap(LaneHeadsUp.next(moments: [moment(3)], distanceBefore: before, step: 3, toStep_m: 805))
        XCTAssertTrue(h.inStage)
        XCTAssertFalse(try XCTUnwrap(LaneHeadsUp.next(moments: [moment(3)], distanceBefore: before, step: 3, toStep_m: 806)).inStage)
        // a window cut short by the tagged lanes
        XCTAssertFalse(try XCTUnwrap(LaneHeadsUp.next(moments: [moment(3, start: 300)], distanceBefore: before, step: 3, toStep_m: 500)).inStage)
    }

    func testPassedMomentsAreSkippedAndNumbersFollowTheList() throws {
        let h = try XCTUnwrap(LaneHeadsUp.next(moments: [moment(1), moment(4)], distanceBefore: before, step: 2, toStep_m: 100))
        XCTAssertEqual(h.number, 2)
        XCTAssertEqual(h.distance_m, 100 + 500 + 3000)
    }

    func testNothingAheadOrTooFar() throws {
        XCTAssertNil(LaneHeadsUp.next(moments: [], distanceBefore: before, step: 0, toStep_m: 10))
        XCTAssertNil(try LaneHeadsUp.next(moments: [moment(1)], distanceBefore: before, step: 2, toStep_m: 10))
        XCTAssertNil(try LaneHeadsUp.next(moments: [moment(4)], distanceBefore: before, step: 1, toStep_m: 6000), "6000 + 2000 + 500 + 3000 is past the look-ahead")
    }
}
