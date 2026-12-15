import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-049 without a matcher (no graph loaded): `MatchedRouteTracker` is `RouteTracker` on the raw fix. With a matcher
/// it is covered on the NC graph by `MatchDrivesTests`.
final class MatchedTrackerTests: XCTestCase {
    func testWithoutMatcherFallsBackToRawSnap() throws {
        let base = try RouteTrackerTests().makeTracker()
        var raw = base, matched = MatchedRouteTracker(route: base.route, line: base.line, matcher: nil)
        for (k, east) in [(1.0, 0.0), (2.5, 15), (3, 55)] {
            let g = RouteTrackerTests().fix(k, east_m: east)
            let m = try XCTUnwrap(matched.update(GPSFix(lat: g.latitude, lon: g.longitude, time_s: k)))
            XCTAssertEqual(m.progress, raw.update(g))
            XCTAssertNil(m.onRoute)
            XCTAssertEqual(m.offRouteOffset_m, m.progress.offset_m)
        }
    }
}
