import Foundation
import XCTest
@testable import LowbridgeEngine

/// LB-059: proves the bundled North Carolina graph (format 1.2, built from the current builder) carries speed limits
/// and road features into a route. Uses data/m4/north-carolina.graph (git-ignored); skipped when absent.
/// Override the path with LB_NC_GRAPH_V12. Prints a summary so the numbers can be pasted into results/m4/LB-059.md.
final class SignProofTests: XCTestCase {
    func testDurhamRouteHasSpeedLimitsAndRoadFeatures() throws {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let path = ProcessInfo.processInfo.environment["LB_NC_GRAPH_V12"] ?? root.appendingPathComponent("data/m4/north-carolina.graph").path
        try XCTSkipUnless(FileManager.default.fileExists(atPath: path), "no format 1.2 NC graph at \(path)")

        let engine = try Engine(graphPath: path)
        var r = RouteRequest(origin: Coordinate(lat: 35.9925, lon: -78.9010),       // downtown Durham
                             destination: Coordinate(lat: 36.0070, lon: -78.9380))  // Duke University Hospital area
        r.departure_time = "2026-12-15T10:00:00-05:00"
        let resp = engine.route(r)
        let route = try XCTUnwrap(resp.route, "no route: \(String(describing: resp.error))")

        let limits = route.speed_limits ?? []
        let feats = route.road_features ?? []
        print("LB-059 proof: distance_m=\(route.distance_m) speed_limits=\(limits.count) road_features=\(feats.count)")
        for l in limits.prefix(5) { print("LB-059 proof: limit \(l.value) \(l.unit) \(l.source) \(l.from_m)-\(l.to_m) m") }
        for f in feats.prefix(5) { print("LB-059 proof: feature \(f.type) at \(f.distance_m) m applies_to=\(f.applies_to)") }

        XCTAssertFalse(limits.isEmpty, "a Durham route should carry speed_limits from the 1.2 graph")
        XCTAssertFalse(feats.isEmpty, "a Durham route should carry road_features from the 1.2 graph")
    }
}
