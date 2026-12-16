import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// Replays recorded GPX drives through RouteTracker, OffRouteDetector and VoicePrompter the way the app's `fix(_:)` does
/// (app/Lowbridge/Lowbridge/Routing.swift) and compares the events with the ones recorded in Drives/<name>.json (LB-057).
/// A fixture holds the route(s) the engine returned (`routes[0]`, then one per reroute) and the `expected` events.
/// After an intended change: `LB_RECORD=1 swift test --filter DriveReplayTests` in app/Guidance, then review `git diff`.
final class DriveReplayTests: XCTestCase {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Drives")

    func testDrives() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertGreaterThanOrEqual(files.count, 3)
        for f in files { try replay(f) }
    }

    func replay(_ file: URL) throws {
        var fx = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let routes = try (fx["routes"] as! [Any]).map {
            try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: $0))
        }
        let gpx = try String(contentsOf: URL(fileURLWithPath: fx["gpx"] as! String, relativeTo: Self.dir), encoding: .utf8)
        let fixes = try NSRegularExpression(pattern: #"lat="([\d.-]+)" lon="([\d.-]+)""#).matches(in: gpx, range: NSRange(gpx.startIndex..., in: gpx))
            .map { m in GeoPoint(latitude: Double(gpx[Range(m.range(at: 1), in: gpx)!])!, longitude: Double(gpx[Range(m.range(at: 2), in: gpx)!])!) }
        let events = try run(routes: routes, fixes: fixes)
        if ProcessInfo.processInfo.environment["LB_RECORD"] != nil {
            fx["expected"] = events
            try JSONSerialization.data(withJSONObject: fx, options: [.sortedKeys, .withoutEscapingSlashes]).write(to: file)
            return
        }
        let want = fx["expected"] as! [String]
        XCTAssertEqual(events, want, "\(file.lastPathComponent): events differ.\n\(diff(want, events))")
    }

    /// The app's per-fix loop: snap, report a step change, speak, reroute after two fixes more than 40 m off the line.
    func run(routes: [Route], fixes: [GeoPoint]) throws -> [String] {
        try drive(routes: routes, fix: { $0 < fixes.count ? fixes[$0] : nil })
    }

    /// The same loop with the fixes pulled one at a time (LB-092: a simulated car reacts to the reroute): `fix(i)` gives
    /// fix number `i`, nil ends the drive; `rerouted` is told when route `n` of `routes` has been loaded.
    func drive(routes: [Route], fix next: (Int) -> GeoPoint?, rerouted: (Route) -> Void = { _ in }) throws -> [String] {
        var out: [String] = [], routeID = 0, step = -1
        var prompter = VoicePrompter(), off = OffRouteDetector()
        func line(_ r: Route) -> [GeoPoint] { r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) } }
        var tracker = RouteTracker(route: routes[0], line: line(routes[0]))
        func speak(_ p: GuidanceProgress, _ i: Int) {
            let ms = tracker.route.maneuvers
            guard p.step > 0, p.step < ms.count, !p.arrived else { return }
            let m = ms[p.step], prev = ms[p.step - 1]
            if let s = prompter.update(route: routeID, step: p.step, type: m.type, instruction: m.instruction,
                                       legSpeed: prev.duration_s > 0 ? prev.distance_m / prev.duration_s : 0, toStep_m: p.toStep_m) {
                out.append("#\(i) say: \(s.text)")
            }
        }
        var i = -1
        while let fix = { i += 1; return next(i) }() {
            guard let p = tracker.update(fix) else { continue }
            if p.step != step { step = p.step; out.append("#\(i) step \(step): \(tracker.route.maneuvers[step].instruction)") }
            speak(p, i)
            if p.arrived { out.append("#\(i) arrived"); break }
            if off.record(offset_m: p.offset_m) {
                out.append("#\(i) off route (\(Int(p.offset_m)) m): reroute requested")
                guard routeID + 1 < routes.count else { continue }
                routeID += 1; step = -1; off.reset(); prompter.onOffRoute()
                tracker = RouteTracker(route: routes[routeID], line: line(routes[routeID]))
                rerouted(routes[routeID])
                out.append("#\(i) route \(routeID + 1) of \(routes.count) loaded")
                if let q = tracker.update(fix) { step = q.step; out.append("#\(i) step \(step): \(tracker.route.maneuvers[step].instruction)"); speak(q, i) }
            }
        }
        return out
    }

    func diff(_ a: [String], _ b: [String]) -> String {
        let d = b.difference(from: a)
        return d.map { c -> String in
            switch c { case .remove(_, let s, _): return "- recorded: \(s)"; case .insert(_, let s, _): return "+ now:      \(s)" }
        }.joined(separator: "\n")
    }
}
