// guidance-dump: what the driver reads and hears on a route, without the app (no audio; text only).
//   guidance-dump <route response.json> [--request <request.json>] [--mph 25,45,70] [--quiet]
// Drives the route line one fix per second and calls the same `VoicePrompter.guide` the app calls. "plan" drives each leg at
// its planned speed; a number drives the whole route at that speed. Per prompt: distance to the maneuver, seconds before it,
// and seconds left after the sentence ends (at about 2.7 words a second). --quiet leaves out the maneuver table.
import Foundation
import LowbridgeEngine
import LowbridgeGuidance

let a = CommandLine.arguments
func opt(_ k: String) -> String? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
guard a.count >= 2, let data = FileManager.default.contents(atPath: a[1]),
      let response = try? JSONDecoder().decode(RouteResponse.self, from: data), let route = response.route else {
    print("usage: guidance-dump <route response.json> [--request <request.json>] [--mph 25,45,70] [--quiet]"); exit(2)
}
let line = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
let request = opt("--request").flatMap { FileManager.default.contents(atPath: $0) }.flatMap { try? JSONDecoder().decode(RouteRequest.self, from: $0) }
let side = request.flatMap { r in
    ArrivalSide.side(route: Array(line.suffix(200)), destination: GeoPoint(latitude: r.destination.lat, longitude: r.destination.lon))?.side
}
var along = [0.0]
for i in line.indices.dropFirst() { along.append(along[i - 1] + RouteTracker.meters(line[i - 1], line[i])) }
let ms = route.maneuvers
func f(_ x: Double) -> String { String(format: "%.0f", x) }
func miles(_ m: Double) -> String { m >= 300 ? String(format: "%.2f mi", m / 1609.344) : "\(f(m * 3.28084)) ft" }
func legSpeed(_ step: Int) -> Double { step > 0 && ms[step - 1].duration_s > 0 ? ms[step - 1].distance_m / ms[step - 1].duration_s : 10 }

if !a.contains("--quiet") {
    print("ROUTE \(String(format: "%.1f", route.distance_m / 1609.344)) mi, \(f(route.duration_s / 60)) min, \(ms.count) maneuvers, destination side: \(side?.word ?? "unknown")")
    for (i, m) in ms.enumerated() {
        var extra: [String] = []
        if !m.road.isEmpty { extra.append("road=\(m.road)") }
        if !m.exit_ref.isEmpty { extra.append("exit=\(m.exit_ref)") }
        if !m.destination_ref.isEmpty { extra.append("sign_ref=\(m.destination_ref)") }
        if !m.destination.isEmpty { extra.append("sign_to=\(m.destination)") }
        if let g = m.lane_guidance {
            extra.append("lanes=" + g.lanes.map { l in (l.preferred ? "*" : l.valid ? "+" : "") + (l.indications.isEmpty ? "?" : l.indications.joined(separator: "&")) }.joined(separator: "|") + " from \(f(g.starts_at_m)) m")
        }
        let near = (route.road_features ?? []).filter { abs($0.distance_m - along[min(m.geometry_index, along.count - 1)]) < 35 && ["stop", "traffic_signals", "give_way"].contains($0.type) }
        if !near.isEmpty { extra.append("at=" + Set(near.map(\.type)).sorted().joined(separator: ",")) }
        print("#\(i) [\(m.type) \(m.modifier ?? "")] \(miles(m.distance_before_m)) after #\(max(i - 1, 0)) | READS: \(m.instruction)" + (extra.isEmpty ? "" : "\n     " + extra.joined(separator: "; ")))
    }
}

for mode in (opt("--mph") ?? "plan").split(separator: ",").map(String.init) {
    print("\nHEARS at \(mode == "plan" ? "planned speed" : "\(mode) mph")")
    var tracker = RouteTracker(route: route, line: line), prompter = VoicePrompter(), arrival = ArrivalAheadCue()
    let lanes = LaneCues(route: route)
    var at = 0.0, seg = 0, shown = -1
    while at <= along.last! {
        while seg < along.count - 2 && along[seg + 1] < at { seg += 1 }
        let span = along[seg + 1] - along[seg], t = span > 0 ? min(max((at - along[seg]) / span, 0), 1) : 0
        let fix = GeoPoint(latitude: line[seg].latitude + t * (line[seg + 1].latitude - line[seg].latitude),
                           longitude: line[seg].longitude + t * (line[seg + 1].longitude - line[seg].longitude))
        guard let p = tracker.update(fix) else { break }
        let v = mode == "plan" ? max(legSpeed(p.step), 4) : (Double(mode) ?? 30) * 0.44704
        if !p.arrived || ms[p.step].type == "arrive" {
            var heard = prompter.guide(route: 1, maneuvers: ms, step: p.step, toStep_m: p.toStep_m, speed_mps: v, at: p.snappedPoint,
                                       features: route.road_features, arrivalSide: side,
                                       avoid: NextTurns.of(ms, step: p.step, toStep_m: p.toStep_m).map { lanes.trapSides(toStep_m: $0.toTurn_m, remaining_m: p.remaining_m) } ?? [])
            if heard == nil, p.step > 0, ms[p.step].type == "arrive" {
                heard = arrival.update(route: 1, side: side, toStep_m: p.toStep_m, legLength_m: ms[p.step - 1].distance_m, legSpeed: legSpeed(p.step), speed_mps: v,
                                       at: p.snappedPoint, busy: false, muted: false, alertsOnly: false, metric: false)
            }
            if let s = heard {
                if p.step != shown { shown = p.step; print("  -> #\(p.step) \(ms[p.step].type)") }
                let talk = Double(s.text.split(separator: " ").count) / 2.7, lead = p.toStep_m / v
                print("     \(miles(p.toStep_m)), \(f(lead)) s before (\(f(lead - talk)) s after it ends): \"\(s.text)\"")
            }
        }
        if at == along.last! { break }
        at = min(at + v, along.last!)
    }
}
