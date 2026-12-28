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
    public var start_before_m: Double       // where to start moving: metres before `location` (805 m, or back to the previous maneuver)
    public var lanes_from_m: Double?        // (absent in routes from before LB-089) how far back the lane count is known (LB-089): draw lanes within it, say only `phrase` before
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

/// Narrows each maneuver's valid lanes to the preferred ones, given the next maneuver that asks something (a change of road
/// name does not): by the next one's lanes within the lane window, and where it has none, by the side it turns to when it is
/// within `nextTurnWindowM`. If that needs the left (right) side of the road, the leftmost (rightmost) valid lane is
/// preferred; otherwise every valid lane stays preferred.
func applyLaneLookahead(_ mans: inout [Maneuver]) {
    for k in mans.indices.dropLast() {
        guard var g = mans[k].lane_guidance else { continue }
        var j = k + 1, gap = mans[k].distance_m
        while j + 1 < mans.count && mans[j].type == "continue" { gap += mans[j].distance_m; j += 1 }
        let want: String
        if let next = mans[j].lane_guidance {
            guard gap <= laneMomentWindowM else { continue }
            want = laneSideNeeded(next)
        } else {
            guard gap <= nextTurnWindowM, let side = sideTaken(mans[j]) else { continue }
            want = side
        }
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

/// LB-089: how far back from each exit or fork (keyed by maneuver index) the target-lane advice carries along the route.
/// The walk goes back over the route's previous edges, up to the lane window or the previous maneuver, and stops at
/// the first edge with no lane count (no guessing), at a different kind of road (ramp against mainline), and at a count
/// change it cannot map. When the count changes, lanes are mapped by side: the exit-side lanes stay exit-side, which
/// works for a left or right target when the upstream road has more lanes than the target uses; a middle target can't be mapped.
func laneReach(_ g: Graph, _ mans: [Maneuver], _ pieces: [(e: Int, pts: [LL], part: Double)], _ startIdx: [Int]) -> [Int: Double] {
    var out: [Int: Double] = [:]
    for (k, m) in mans.enumerated() where k > 0 {
        guard ["off_ramp", "fork", "keep"].contains(m.type), let lg = m.lane_guidance,
              let i = startIdx.firstIndex(of: m.geometry_index), i > 0, i <= pieces.count else { continue }
        let n = lg.lanes.count, t = lg.lanes.indices.filter { lg.lanes[$0].preferred }
        guard n > 1, !t.isEmpty, t.count < n else { continue }
        let side = t.first! == 0 ? "left" : t.last! == n - 1 ? "right" : "middle"
        let link = g.flags(pieces[i - 1].e) & EdgeFlag.link
        let limit = min(laneMomentWindowM, m.distance_before_m)
        var reach = 0.0, j = i - 1
        while j >= 0 && reach < limit {
            let e = pieces[j].e, c = j == i - 1 ? n : g.corridorLanes(e)
            guard c > 0, g.flags(e) & EdgeFlag.link == link, c == n || (side != "middle" && c > t.count) else { break }
            reach += g.lengthM(e) * pieces[j].part
            j -= 1
        }
        out[k] = max(reach, lg.starts_at_m)
    }
    return out
}

/// The lane moments of a route: freeway exits and forks that have lane data and need a particular lane.
/// `reach` (from `laneReach`) says how far back the lane count is known; without it, the tagged way's `starts_at_m`.
func laneMoments(_ mans: [Maneuver], reach: [Int: Double] = [:]) -> [LaneMoment] {
    var out: [LaneMoment] = []
    for (k, m) in mans.enumerated() where k > 0 {
        let kind = m.type == "off_ramp" ? "exit" : ["fork", "keep"].contains(m.type) ? "fork" : nil
        guard let kind, let g = m.lane_guidance else { continue }
        let n = g.lanes.count, t = g.lanes.indices.filter { g.lanes[$0].preferred }
        guard n > 1, !t.isEmpty, t.count < n else { continue }  // all lanes work: nothing to say
        // The phrase is said from the usual distance; the lanes are drawn only as far back as they are known.
        let usual = min(laneMomentWindowM, m.distance_before_m)
        let known = max(reach[k] ?? 0, g.starts_at_m)
        let start = (usual / 10).rounded() * 10, from = known > 0 ? (min(usual, known) / 10).rounded() * 10 : start
        let chained = k > 1 && m.distance_before_m < laneMomentWindowM  // the previous maneuver is inside the window
        let side = t.first! == 0 && t.last! < n - 1 ? "left" : t.last! == n - 1 && t.first! > 0 ? "right" : "middle"
        out.append(LaneMoment(maneuver_index: k, kind: kind, location: m.location, road: m.road, exit_ref: m.exit_ref, lane_count: n,
                              target_lanes: t, side: side, start_before_m: start, lanes_from_m: from, chained_to_previous: chained,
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
