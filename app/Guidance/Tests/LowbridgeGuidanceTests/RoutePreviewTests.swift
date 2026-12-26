import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class RoutePreviewTests: XCTestCase {
    func testTheLabelSitsWhereTheRoutesPart() throws {
        let straight = [[-78.90, 36.00], [-78.88, 36.00]]
        let detour = [[-78.90, 36.00], [-78.89, 36.01], [-78.88, 36.00]]
        let p = try XCTUnwrap(RouteLabel.point(detour, apartFrom: [straight]))
        XCTAssertEqual(p[0], -78.89, accuracy: 0.002)
        XCTAssertGreaterThan(p[1], 36.008)
        XCTAssertEqual(try XCTUnwrap(RouteLabel.point(straight, apartFrom: []))[0], -78.89, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(RouteLabel.point(straight, apartFrom: [straight]))[0], -78.89, accuracy: 0.001)
    }

    private func route(_ name: String) throws -> Route {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).route.json")
        struct Wrapper: Decodable { var routes: [Route] }
        let data = try Data(contentsOf: url)
        return try (try? JSONDecoder().decode(Route.self, from: data)) ?? JSONDecoder().decode(Wrapper.self, from: data).routes[0]
    }

    /// The Durham trip of the design: NC 147, then an exit soon after the merge.
    func testAnExitSoonAfterTheMerge() throws {
        let h = try XCTUnwrap(HardMoment.first(route: try route("lb091-nc147-exit4a")))
        XCTAssertEqual(h.title, "A quick exit on NC-147")
        XCTAssertEqual(h.exitNumber, "4A")
        XCTAssertTrue(h.afterMerge)
        XCTAssertNil(HardMoment.first(route: try route("lb091-nc147-exit3")))  // over a mile after the merge: not quick
    }

    func testNothingWithoutLaneData() throws {
        var r = try route("lb091-nc147-exit4a")
        r.lane_moments = nil
        XCTAssertNil(HardMoment.first(route: r))
    }

    func testWords() {
        let h = HardMoment(exit: true, exitNumber: "4A", road: "NC-147", after_m: 700, prior: "merge", lanes: "right lane", side: "right")
        XCTAssertEqual(h.title, "A quick exit on NC-147")
        XCTAssertEqual(h.text(distance: "0.4 mi"), "Exit 4A is only 0.4 mi after you merge. It uses the right lane.")
        var after = h
        after.prior = "off_ramp"
        XCTAssertEqual(after.text(distance: "0.4 mi"), "Exit 4A is only 0.4 mi after the exit before it. It uses the right lane.")
        after.prior = "turn"
        XCTAssertEqual(after.text(distance: "0.4 mi"), "Exit 4A is only 0.4 mi after your turn. It uses the right lane.")
    }
}
