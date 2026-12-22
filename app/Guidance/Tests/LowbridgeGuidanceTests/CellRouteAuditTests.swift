import Foundation
import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// NAV-6: drives routes planned on the US graph cells (JSON of `lowbridge-cells route`, one per file in the folder named by `NAV6_ROUTES`)
/// through the same pieces the app uses per fix: `RouteSimulator` (LB-092) with GPS noise, `RouteTracker`, `OffRouteDetector`, the voice prompter with
/// chaining and reassurance, road warnings, the lane stage and the speed limit coverage. One JSON line per route goes to `NAV6_OUT`.
/// Skipped when the variable is not set (the routes are not in the repository).
final class CellRouteAuditTests: XCTestCase {
    func testAuditCellRoutes() throws {
        guard let dir = ProcessInfo.processInfo.environment["NAV6_ROUTES"] else { throw XCTSkip("NAV6_ROUTES not set") }
        let outPath = ProcessInfo.processInfo.environment["NAV6_OUT"] ?? "/dev/stdout"
        var lines: [String] = []
        for f in try FileManager.default.contentsOfDirectory(atPath: dir).filter({ $0.hasSuffix(".json") }).sorted() {
            guard let data = FileManager.default.contents(atPath: dir + "/" + f),
                  let resp = try? JSONDecoder().decode(RouteResponse.self, from: data), let route = resp.route else { continue }
            lines.append(String(decoding: try JSONSerialization.data(withJSONObject: audit(f, route), options: [.sortedKeys]), as: UTF8.self))
        }
        try lines.joined(separator: "\n").appending("\n").write(toFile: outPath, atomically: true, encoding: .utf8)
    }

    func audit(_ name: String, _ r: Route) -> [String: Any] {
        let line = r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        var sim = RouteSimulator(route: r, line: line, noise: .gps)
        var tracker = RouteTracker(route: r, line: line)
        var off = OffRouteDetector(), voice = VoicePrompter()
        var spoken: [(step: Int, text: String, d: Double)] = [], steps = Set<Int>(), promptedSteps = Set<Int>(), reroutes = 0, fixes = 0, backwards = 0
        var lastStep = 0, seq: [Int] = []
        while let fix = sim.step() {
            fixes += 1
            guard let p = tracker.update(fix.point) else { continue }
            if p.step < lastStep { backwards += 1 }
            lastStep = max(lastStep, p.step); steps.insert(p.step); if seq.last != p.step { seq.append(p.step) }
            if off.record(offset_m: p.offset_m, at: fix.point, speed_mps: fix.speed_mps, accuracy_m: fix.accuracy_m) { reroutes += 1; off.reset(anchor: fix.point) }
            guard p.step > 0, p.step < r.maneuvers.count, !p.arrived else { continue }
            let m = r.maneuvers[p.step], prev = r.maneuvers[p.step - 1]
            let ls = prev.duration_s > 0 ? prev.distance_m / prev.duration_s : 0
            if let s = voice.reassure(route: 1, step: p.step, road: prev.road, toStep_m: p.toStep_m, legLength_m: prev.distance_m) { spoken.append((p.step, s.text, p.toStep_m)) }
            let next = p.step + 1 < r.maneuvers.count ? r.maneuvers[p.step + 1] : nil
            if let s = voice.update(route: 1, step: p.step, type: m.type, instruction: VoicePrompt.chained(m, next: next, legSpeed: ls), legSpeed: ls, toStep_m: p.toStep_m) {
                spoken.append((p.step, s.text, p.toStep_m)); promptedSteps.insert(p.step)
            }
        }
        let ws = RoadWarnings.all(route: r, vehicle: nil, cameras: true)
        var kinds: [String: Int] = [:]
        for w in ws { kinds[w.kind.rawValue, default: 0] += 1 }
        let lim = (r.speed_limits ?? []).reduce(0.0) { $0 + max($1.to_m - $1.from_m, 0) }
        let stage = LaneStagePlanner(route: r)
        let turns = (1..<max(r.maneuvers.count - 1, 1)).filter { _ in true }
        let unprompted = turns.filter { !promptedSteps.contains($0) }.map { r.maneuvers[$0].instruction }
        let types = Dictionary(grouping: r.maneuvers, by: \.type).mapValues(\.count)
        return [
            "route": name, "km": (r.distance_m / 100).rounded() / 10, "maneuvers": r.maneuvers.count, "types": types, "fixes": fixes,
            "reroutes_false": reroutes, "step_backwards": backwards, "prompts": spoken.count,
            "unprompted": unprompted, "step_sequence": seq, "spoken": spoken.map { "\($0.step)|\(Int($0.d))|\($0.text)" },
            "limit_cover_pct": r.distance_m > 0 ? (1000 * lim / r.distance_m).rounded() / 10 : 0, "limit_spans": r.speed_limits?.count ?? 0,
            "warnings": kinds, "lane_moments": r.lane_moments?.count ?? 0, "lane_corridors": r.lane_corridors?.count ?? 0, "lane_stages": stage.isEmpty ? 0 : 1,
            "lane_guidance": r.maneuvers.filter { $0.lane_guidance != nil }.count,
            "exit_refs": r.maneuvers.filter { !$0.exit_ref.isEmpty }.count, "exit_like": r.maneuvers.filter { ["off_ramp", "fork", "keep"].contains($0.type) }.count,
            "no_road": r.maneuvers.filter { $0.type == "turn" && $0.road.isEmpty }.count,
            "route_warnings": r.warnings.map(\.code),
        ]
    }
}
