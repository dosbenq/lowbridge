import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

final class RoutePreviewTests: XCTestCase {
    func testTheLabelSitsWhereTheRoutesPart() throws {
        let straight: [[Double]] = [[-78.90, 36.00], [-78.88, 36.00]]
        let detour: [[Double]] = [[-78.90, 36.00], [-78.89, 36.01], [-78.88, 36.00]]
        let p = try XCTUnwrap(RouteLabel.point(detour, apartFrom: [straight]))
        XCTAssertEqual(p[0], -78.89, accuracy: 0.002)
        XCTAssertGreaterThan(p[1], 36.008)
        XCTAssertEqual(try XCTUnwrap(RouteLabel.point(straight, apartFrom: []))[0], -78.89, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(RouteLabel.point(straight, apartFrom: [straight]))[0], -78.89, accuracy: 0.001)
    }

    func testFourLabelsDoNotStack() throws {
        // four routes that run almost together, a few metres apart: without care their labels land on one spot
        let lines: [[[Double]]] = (0..<4).map { (i: Int) -> [[Double]] in
            let dx: Double = Double(i) * 0.0001
            let from: [Double] = [-78.90 + dx, 36.00]
            let to: [Double] = [-78.74 + dx, 36.04]
            return [from, to]
        }
        let places = RouteLabel.points(lines).compactMap { $0 }
        XCTAssertEqual(places.count, 4)
        // metres a screen point stands for when all four are fitted: here the width decides
        let west: [Double] = [-78.90 - RouteLabel.pad, 36.00]
        let east: [Double] = [-78.7397 + RouteLabel.pad, 36.00]
        let scale: Double = TurnLanes.meters(west, east) / RouteLabel.fitted.width
        for (i, a) in places.enumerated() {
            XCTAssertGreaterThanOrEqual(RouteLabel.clearance(a, of: Array(places[(i + 1)...]), metresPerPoint: scale), 0.99)
        }
    }

    func testALabelDoesNotCoverTheDestinationPin() throws {
        // out to the east and back again, ending just beside the middle of the way out
        let line: [[Double]] = [[-78.90, 36.00], [-78.86, 36.00], [-78.875, 36.0005]]
        let end = line[2]
        let west: [Double] = [-78.90 - RouteLabel.pad, 36.00]
        let east: [Double] = [-78.86 + RouteLabel.pad, 36.00]
        let scale: Double = TurnLanes.meters(west, east) / RouteLabel.fitted.width
        let pin: [RouteLabel.Mark] = [.destination(end), .start(line[0])]
        let alone = try XCTUnwrap(RouteLabel.point(line, apartFrom: []))
        XCTAssertLessThan(RouteLabel.clearance(alone, of: pin, metresPerPoint: scale), 1, "the middle of this line is under the pin")
        let placed = try XCTUnwrap(RouteLabel.points([line])[0])
        XCTAssertGreaterThanOrEqual(RouteLabel.clearance(placed, of: pin, metresPerPoint: scale), 0.99)
    }

    func testLabelsThatAreAlreadyApartStayWhereTheRoutesPart() throws {
        let straight: [[Double]] = [[-78.90, 36.00], [-78.88, 36.00]]
        let detour: [[Double]] = [[-78.90, 36.00], [-78.89, 36.01], [-78.88, 36.00]]
        let places = RouteLabel.points([straight, detour])
        XCTAssertEqual(places[0], RouteLabel.point(straight, apartFrom: [detour]))
        XCTAssertEqual(places[1], RouteLabel.point(detour, apartFrom: [straight]))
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
