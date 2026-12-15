// Lane moments (LB-067, concept UI-2, route.md "Lane moments"): look ahead from each maneuver to the next one to fill
// `lanes[].preferred`, carry the target lane back to where the driver should start moving, and list the moments per route.
import Foundation

/// Lanes are shown from this far before a maneuver (0.5 mi, the same window as the LB-029 lane strip).
public let laneMomentWindowM = 805.0
/// Below this lane-estimate confidence no lanes are drawn (LB-069 owns the estimate; the rule is the concept's 80%).
public let laneDisplayThreshold = 0.8

/// A stretch before a freeway exit or fork where the driver should be in particular lane(s).
public struct LaneMoment: Codable, Equatable {
    public var maneuver_index: Int
    public var kind: String                 // "exit" (off_ramp) or "fork" (fork, keep)
    public var location: Coordinate         // of the maneuver
    public var road: String                 // what the driver reads after the maneuver, as on the maneuver
    public var exit_ref: String
    public var lane_count: Int
    public var target_lanes: [Int]          // 0-based from the left, the maneuver's preferred lanes
    public var side: String                 // "left", "right" or "middle"
    public var start_before_m: Double       // where to start moving: metres before `location`
    public var chained_to_previous: Bool    // the previous maneuver cuts the stretch short (back to back)
    public var phrase: String               // "right lane from 0.5 mi"
}

/// What the app shows for a moment, given the lane estimate.
public enum LaneDisplay: Equatable {
    case lanes(LaneMoment)       // estimate is good enough: draw the lanes
    case spokenOnly(String)      // draw no lanes, ease back to normal navigation, still say the lane
}

/// Estimate below 80% (or unknown) draws no lanes; the phrase still says which lane the exit uses.
public func laneDisplay(_ m: LaneMoment, confidence: Double?, threshold: Double = laneDisplayThreshold) -> LaneDisplay {
    if let c = confidence, c >= threshold { return .lanes(m) }
    return .spokenOnly(m.phrase)
}

/// Narrows each maneuver's valid lanes to the preferred ones, given the next maneuver (within the lane window).
/// If the next maneuver needs the left (right) side of its road, the leftmost (rightmost) valid lane is preferred;
/// with no side needed, or no lane data on the next maneuver, every valid lane stays preferred.
func applyLaneLookahead(_ mans: inout [Maneuver]) {
    for k in mans.indices.dropLast() {
        guard var g = mans[k].lane_guidance, mans[k].distance_m <= laneMomentWindowM,
              let next = mans[k + 1].lane_guidance else { continue }
        let want = laneSideNeeded(next)
        let valid = g.lanes.indices.filter { g.lanes[$0].valid }
        guard want != "any", let pick = want == "left" ? valid.first : valid.last else { continue }
        for i in g.lanes.indices { g.lanes[i].preferred = i == pick }
        mans[k].lane_guidance = g
    }
}

/// Which side of its road a maneuver's valid lanes sit on: "left", "right", or "any" (all lanes, or in the middle).
func laneSideNeeded(_ g: LaneGuidance) -> String {
    let v = g.lanes.indices.filter { g.lanes[$0].valid }
    guard let lo = v.first, let hi = v.last, v.count < g.lanes.count else { return "any" }
    let left = lo, right = g.lanes.count - 1 - hi
    return left < right ? "left" : left > right ? "right" : "any"
}

/// The lane moments of a route: freeway exits and forks that have lane data and need a particular lane.
func laneMoments(_ mans: [Maneuver]) -> [LaneMoment] {
    var out: [LaneMoment] = []
    for (k, m) in mans.enumerated() where k > 0 {
        let kind = m.type == "off_ramp" ? "exit" : ["fork", "keep"].contains(m.type) ? "fork" : nil
        guard let kind, let g = m.lane_guidance else { continue }
        let n = g.lanes.count, t = g.lanes.indices.filter { g.lanes[$0].preferred }
        guard n > 1, !t.isEmpty, t.count < n else { continue }  // all lanes work: nothing to say
        var start = min(laneMomentWindowM, m.distance_before_m)
        if g.starts_at_m > 0 { start = min(start, g.starts_at_m) }
        start = (start / 10).rounded() * 10
        let chained = k > 1 && m.distance_before_m < laneMomentWindowM  // the previous maneuver is inside the window
        let side = t.first! == 0 && t.last! < n - 1 ? "left" : t.last! == n - 1 && t.first! > 0 ? "right" : "middle"
        out.append(LaneMoment(maneuver_index: k, kind: kind, location: m.location, road: m.road, exit_ref: m.exit_ref, lane_count: n,
                              target_lanes: t, side: side, start_before_m: start, chained_to_previous: chained,
                              phrase: "\(lanePhrase(t, of: n)) from \(distancePhrase(start))"))
    }
    return out
}

/// "right lane", "two left lanes", "middle lane", "second lane from the right".
func lanePhrase(_ t: [Int], of n: Int) -> String {
    let lo = t.first!, hi = t.last!, left = lo, right = n - 1 - hi
    let words = ["", "", "two", "three", "four", "five", "six"]
    let c = t.count, count = c < words.count ? words[c] : "\(c)"
    if left == 0 { return c == 1 ? "left lane" : "\(count) left lanes" }
    if right == 0 { return c == 1 ? "right lane" : "\(count) right lanes" }
    if left == right { return c == 1 ? "middle lane" : "middle \(count) lanes" }
    let ord = ["", "", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth"]
    let (idx, from) = right < left ? (right + 1, "right") : (left + 1, "left")
    let o = idx < ord.count ? ord[idx] : "\(idx)th"
    return c == 1 ? "\(o) lane from the \(from)" : "\(count) lanes, \(o) from the \(from)"
}

/// "0.5 mi" from 0.2 mi up, else feet to the nearest 100 (en-US).
func distancePhrase(_ m: Double) -> String {
    let mi = m / 1609.344
    if mi >= 0.2 { return String(format: "%.1f mi", (mi * 10).rounded() / 10) }
    return "\(max(100, Int((m * 3.28084 / 100).rounded()) * 100)) ft"
}
