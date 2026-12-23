import Foundation
import XCTest
@testable import LowbridgeEngine
@testable import LowbridgeHorizon

/// NAV-17: drives on the real US cells, no route: GPX -> window -> join -> matcher -> horizon. Needs `data/ww20/cells` (not in git).
final class CellWindowDriveTests: XCTestCase {
    static let cells = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../../data/ww20/cells").standardized
    static let out = ProcessInfo.processInfo.environment["NAV17_OUT"].map { URL(fileURLWithPath: $0) }

    struct Trip { let name: String, from: (Double, Double), to: (Double, Double), speed: Double }
    static let trips = [
        Trip(name: "chicago", from: (41.8819, -87.6278), to: (41.9742, -87.9073), speed: 20),   // the Loop to O'Hare, I-90
        Trip(name: "dallas", from: (32.7767, -96.7970), to: (33.0198, -96.6989), speed: 22),     // downtown to Plano, US-75
        Trip(name: "montana", from: (46.8721, -113.9940), to: (46.2480, -114.1600), speed: 27),  // Missoula to Hamilton, US-93
    ]

    func resident() -> Double {
        #if canImport(Darwin)
        var info = mach_task_basic_info(), count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: 1) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
        return r == KERN_SUCCESS ? Double(info.resident_size) / 1e6 : 0
        #else
        return 0  // resident size is only measured on the Mac
        #endif
    }

    /// Fixes at 1 Hz along a polyline at `speed` m/s.
    static func fixes(_ line: [[Double]], speed: Double) -> [GPSFix] {
        var out: [GPSFix] = [], t = 0.0, carry = 0.0
        for i in 1..<line.count {
            let a = (line[i - 1][1], line[i - 1][0]), b = (line[i][1], line[i][0])
            let len = MapMatcher.meters(a.0, a.1, b.0, b.1)
            guard len > 0 else { continue }
            let h = bearing((lat: a.0, lon: a.1), (lat: b.0, lon: b.1))
            var d = carry
            while d < len {
                let f = d / len
                out.append(GPSFix(lat: a.0 + f * (b.0 - a.0), lon: a.1 + f * (b.1 - a.1), course_deg: h, speed_mps: speed, time_s: t)); t += 1; d += speed
            }
            carry = d - len
        }
        return out
    }

    func testDrivesWithNoRoute() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.cells.appending(path: "cells.json").path), "US cells not on this machine")
        var report = "trip,fixes,matched_pct,limit_pct,features_seen,rebuilds,max_tiles,build_s_max,build_s_mean,peak_mb_before,peak_mb_after\n"
        for trip in Self.trips {
            let store = try CellStore(root: Self.cells)
            store.maxCached = 6; store.scratchDirectory = FileManager.default.temporaryDirectory
            let router = CellRouter(store: store, config: CorridorConfig(parsing: "auto,end4,pop30"))
            var req = RouteRequest(origin: Coordinate(lat: trip.from.0, lon: trip.from.1), destination: Coordinate(lat: trip.to.0, lon: trip.to.1))
            req.departure_time = "2026-12-16T15:00:00Z"
            let line = try XCTUnwrap(try router.route(req).response.route, trip.name).geometry.coordinates
            let drive = Self.fixes(line, speed: trip.speed)
            store.clearCache()
            let mem0 = resident()
            let win = try CellWindow(store: store)
            var held = Set<CellTile>(), g: CellWindowGraph?, matcher: MapMatcher?, horizon: Horizon?, feed = AheadFeed()
            var matched = 0, limit = 0, features = 0, rebuilds = 0, maxTiles = 0, builds: [Double] = [], peak = mem0
            var gpx = "<?xml version=\"1.0\"?><gpx version=\"1.1\" creator=\"nav17\"><trk><trkseg>\n"
            for f in drive {
                gpx += "<trkpt lat=\"\(f.lat)\" lon=\"\(f.lon)\"><time>\(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_000 + f.time_s)))</time></trkpt>\n"
                let want = win.wanted(lat: f.lat, lon: f.lon, heading_deg: f.course_deg, speed_mps: f.speed_mps, held: held)
                if g == nil || win.policy.needsRebuild(wanted: want, held: held) {
                    guard let n = try win.build(want) else { continue }
                    g = n; held = n.tiles; rebuilds += 1; maxTiles = max(maxTiles, held.count); builds.append(n.total_s)
                    matcher = n.engine.makeMatcher(); horizon = Horizon(graph: n.engine.graph); feed = AheadFeed(); peak = max(peak, resident())
                }
                guard let m = matcher, let h = horizon else { continue }
                let road = m.update(f)
                if road != nil { matched += 1 }
                let msgs = h.update(fix: MatchedFix(edge: road?.edge, edge_offset_m: road.map { $0.frac * h.graph.lengthM($0.edge) } ?? 0, heading_deg: f.course_deg,
                                                    speed_mps: f.speed_mps ?? 0, time: Date(timeIntervalSinceReferenceDate: f.time_s), lat: road?.lat, lon: road?.lon,
                                                    accuracy_m: road?.distance_m))
                let st = (try? feed.apply(msgs)) ?? feed.state
                if st.speedLimit?.value != nil { limit += 1 }
                features += st.features.count
            }
            gpx += "</trkseg></trk></gpx>\n"
            let n = Double(drive.count)
            report += "\(trip.name),\(drive.count),\(Int(Double(matched) / n * 100)),\(Int(Double(limit) / n * 100)),\(features),\(rebuilds),\(maxTiles),"
                + String(format: "%.2f,%.2f,%.0f,%.0f\n", builds.max() ?? 0, builds.reduce(0, +) / Double(max(builds.count, 1)), mem0, peak)
            if let o = Self.out { try? FileManager.default.createDirectory(at: o, withIntermediateDirectories: true); try gpx.write(to: o.appending(path: "\(trip.name).gpx"), atomically: true, encoding: .utf8) }
            XCTAssertGreaterThan(Double(matched) / n, 0.9, trip.name)
            XCTAssertGreaterThan(Double(limit) / n, 0.5, trip.name)
        }
        print(report)
        if let o = Self.out { try report.write(to: o.appending(path: "window-drives.csv"), atomically: true, encoding: .utf8) }
    }
}
