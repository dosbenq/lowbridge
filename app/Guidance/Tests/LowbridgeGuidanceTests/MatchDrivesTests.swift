import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// LB-049 evaluation on the NC graph: the noisy drives in app/scripts/drives (make_match_drives.py), nearest road and
/// route snapping (before) against the matcher (after). Opt-in, as it loads the NC graph (90 s in a debug build):
///   LOWBRIDGE_GRAPH=$PWD/data/m3/north-carolina.graph swift test -c release --filter MatchDrivesTests   (from app/Guidance)
/// Prints the Markdown table of results/m5/LB-049.md.
final class MatchDrivesTests: XCTestCase {
    static let drives = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../scripts/drives").standardized

    struct Row { var fix: GPSFix; var truth: (lat: Double, lon: Double, bearing: Double); var onPlan: Bool }

    func load(_ url: URL) throws -> (plan: [Double], rows: [Row]) {
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let plan = lines[0].dropFirst("# plan ".count).split(separator: ",").map { Double($0)! }
        let rows = lines.dropFirst(2).map { l -> Row in
            let c = l.split(separator: ",").map { Double($0)! }
            return Row(fix: GPSFix(lat: c[1], lon: c[2], course_deg: c[3], speed_mps: c[4], time_s: c[0]),
                       truth: (c[5], c[6], c[7]), onPlan: c[8] == 1)
        }
        return (plan, rows)
    }

    func testDrives() throws {
        guard let path = ProcessInfo.processInfo.environment["LOWBRIDGE_GRAPH"] else { throw XCTSkip("set LOWBRIDGE_GRAPH to run") }
        let engine = try Engine(graphPath: path)
        let drives = try FileManager.default.contentsOfDirectory(at: Self.drives, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "csv" }.sorted { $0.path < $1.path }
        XCTAssertFalse(drives.isEmpty)
        var table = ["| Drive | Fixes (off plan) | Nearest edge: exact / ±1 fix / wrong way | Matcher: exact / ±1 fix / wrong way | ms/fix | Route state correct: before / after | False reroutes: before / after | Reroute delay s: before / after |",
                     "|---|---|---|---|---|---|---|---|"]
        for url in drives {
            let (plan, rows) = try load(url)
            let g = engine.graph, m = engine.makeMatcher()
            // Truth: the directed edges under the true point that run the true way.
            func truth(_ r: Row) -> Set<Int> {
                Set(m.roads(near: r.truth.lat, r.truth.lon, radius_m: 2).filter { MapMatcher.angle($0.bearing_deg, r.truth.bearing) <= 45 }.map(\.edge))
            }
            // Scores: (on the true edge, on it or on the true edge one fix before or after, on the true edge's twin).
            let truths = rows.map(truth)
            var n = 0, before = (0, 0, 0), after = (0, 0, 0), ms = 0.0
            func score(_ e: Int?, _ k: Int, _ s: inout (Int, Int, Int)) {
                guard let e else { return }
                let near = truths[max(k - 1, 0)...min(k + 1, rows.count - 1)].reduce(Set<Int>()) { $0.union($1) }
                s.0 += truths[k].contains(e) ? 1 : 0; s.1 += near.contains(e) ? 1 : 0
                s.2 += truths[k].contains { g.twin($0) == e } ? 1 : 0
            }
            for (k, r) in rows.enumerated() where !truths[k].isEmpty {
                n += 1
                score(m.nearest(r.fix)?.edge, k, &before)
                let t0 = DispatchTime.now().uptimeNanoseconds
                let a = m.update(r.fix)
                ms += Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
                score(a?.edge, k, &after)
            }
            XCTAssertGreaterThanOrEqual(after.0, before.0, url.lastPathComponent)
            // Route state along the planned route: today's tracker (40 m, two fixes) against the matched one.
            let route = try XCTUnwrap(engine.route(RouteRequest(origin: Coordinate(lat: plan[0], lon: plan[1]),
                                                                destination: Coordinate(lat: plan[2], lon: plan[3]))).route)
            let line = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
            var old = RouteTracker(route: route, line: line), new = MatchedRouteTracker(route: route, line: line, matcher: engine.makeMatcher())
            var dOld = OffRouteDetector(), dNew = OffRouteDetector()
            var sn = 0, state = (0, 0), falseRR = (0, 0), firing = (false, false), offSince: Double?, delay: ([Double], [Double]) = ([], [])
            for r in rows {
                guard let p = old.update(GeoPoint(latitude: r.fix.lat, longitude: r.fix.lon)), let q = new.update(r.fix) else { continue }
                sn += 1
                let f = (dOld.record(offset_m: p.offset_m), dNew.record(offset_m: q.offRouteOffset_m))
                state.0 += (p.offset_m <= 40) == r.onPlan ? 1 : 0
                state.1 += (q.offRouteOffset_m <= 40) == r.onPlan ? 1 : 0
                if !r.onPlan && offSince == nil { offSince = r.fix.time_s }
                if r.onPlan { offSince = nil }
                if f.0 && !firing.0 { if r.onPlan { falseRR.0 += 1 } else if let s = offSince { delay.0.append(r.fix.time_s - s) } }
                if f.1 && !firing.1 { if r.onPlan { falseRR.1 += 1 } else if let s = offSince { delay.1.append(r.fix.time_s - s) } }
                firing = f
            }
            XCTAssertGreaterThanOrEqual(state.1, state.0 - 3, url.lastPathComponent)
            let off = rows.filter { !$0.onPlan }.count
            func pct(_ k: Int, of d: Int? = nil) -> String { String(format: "%.1f%%", 100 * Double(k) / Double(max(d ?? n, 1))) }
            func s(_ d: [Double]) -> String { d.isEmpty ? (off > 0 ? "missed" : "-") : d.map { String(Int($0)) }.joined(separator: ", ") }
            table.append("| \(url.deletingPathExtension().lastPathComponent) | \(n) (\(off)) | \(pct(before.0)) / \(pct(before.1)) / \(before.2) | \(pct(after.0)) / \(pct(after.1)) / \(after.2) | "
                         + String(format: "%.2f", ms / Double(max(n, 1))) + " | \(pct(state.0, of: sn)) / \(pct(state.1, of: sn)) | \(falseRR.0) / \(falseRR.1) | \(s(delay.0)) / \(s(delay.1)) |")
        }
        print(table.joined(separator: "\n"))
    }
}
