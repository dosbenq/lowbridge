// Lane guidance from OSM turn:lanes on the approach to a maneuver (route.md "Lane guidance", LB-029).
import Foundation

public struct LaneGuidance: Codable, Equatable {
    public struct Lane: Codable, Equatable {
        public var indications: [String]
        public var valid: Bool, preferred: Bool
        public var active_indication: String?
        public init(indications: [String], valid: Bool, preferred: Bool, active_indication: String? = nil) {
            (self.indications, self.valid, self.preferred, self.active_indication) = (indications, valid, preferred, active_indication)
        }
        public func encode(to enc: Encoder) throws {  // active_indication is written as null, not left out
            var c = enc.container(keyedBy: CodingKeys.self)
            try c.encode(indications, forKey: .indications); try c.encode(valid, forKey: .valid)
            try c.encode(preferred, forKey: .preferred); try c.encode(active_indication, forKey: .active_indication)
        }
    }
    public var lanes: [Lane]
    public var starts_at_m: Double
    public var source = "osm_turn_lanes"
}

/// graph.md `LANES` bit order.
let laneNames = ["through", "left", "slight_left", "sharp_left", "right", "slight_right", "sharp_right", "reverse",
                 "merge_to_left", "merge_to_right", "none"]

/// Indications that can carry the maneuver, best tier first; nil for maneuvers that get no lanes.
/// `none` (no marking) counts as through only; a `merge_to_*` lane is valid only for a merge.
func laneTiers(_ type: String, _ mod: String) -> [[String]]? {
    if ["depart", "arrive", "roundabout"].contains(type) { return nil }
    if type == "merge" { return [["through", "none", "merge_to_left", "merge_to_right"]] }
    if type == "u_turn" || mod == "uturn" { return [["reverse"]] }
    if mod == "straight" { return type.hasSuffix("ramp") ? nil : [["through", "none"]] }  // a ramp with no side: unknown lane
    let side = mod.hasSuffix("left") ? "left" : "right"
    if mod.hasPrefix("slight") || mod.hasPrefix("sharp") { return [[mod], [side]] }
    return [[side], ["slight_" + side, "sharp_" + side]]
}

/// Lanes for maneuver m from the turn:lanes of the edge that reaches its junction. Lanes describe the end of the
/// tagged way, so they are used only when that way ends at the junction (or within 30 m after it). No match, an unknown value or no tags: nil.
func laneGuidance(_ g: Graph, _ m: Maneuver, _ pieces: [(e: Int, pts: [LL], part: Double)], _ startIdx: [Int]) -> LaneGuidance? {
    guard let i = startIdx.firstIndex(of: m.geometry_index), i > 0, i < pieces.count,
          var tiers = laneTiers(m.type, m.modifier ?? "straight") else { return nil }
    let a = pieces[i - 1].e, way = g.wayId(a)
    guard let lanes = g.approachLanes(a) else { return nil }
    // A keep or fork onto the main line: through lanes, if the lanes mark the other branch on the other side.
    if m.type == "keep" || m.type == "fork", let mod = m.modifier, mod != "straight" {
        let other = mod.hasSuffix("left") ? "right" : "left"
        if lanes.contains(where: { $0.contains { $0.hasSuffix(other) && !$0.hasPrefix("merge") } }) { tiers.append(["through", "none"]) }
    }
    guard let tier = tiers.first(where: { t in lanes.contains { !Set($0).isDisjoint(with: t) } }) else { return nil }
    var start = 0.0
    var j = i - 1  // the tagged way's run on the route, up to the junction
    while j >= 0 && g.wayId(pieces[j].e) == way { start += g.lengthM(pieces[j].e) * pieces[j].part; j -= 1 }
    return LaneGuidance(lanes: lanes.map { ind in
        let act = tier.first { ind.contains($0) }
        return .init(indications: ind, valid: act != nil, preferred: act != nil, active_indication: act)
    }, starts_at_m: (min(start, m.distance_before_m) * 10).rounded() / 10)
}

extension Graph {
    /// The lanes (indications, left to right) on the approach edge `a` to a junction, from its turn:lanes; nil when
    /// not tagged, when a value is unknown, or when the tagged way runs on more than 30 m past the junction (OSM lanes
    /// describe the end of a way; a slip lane that leaves just before the stop line is within the 30 m).
    public func approachLanes(_ a: Int) -> [[String]]? {
        let way = wayId(a), masks = turnLanes(a)
        guard !masks.isEmpty, masks.allSatisfy({ $0 & 0x8000 == 0 }) else { return nil }
        var e = a, run = 0.0
        while let n = outEdges(target(e)).first(where: { wayId($0) == way && target($0) != source(e) }) {
            run += lengthM(n); e = n
            if run >= 30 { return nil }
        }
        return masks.map { mk in laneNames.indices.filter { mk & (1 << $0) != 0 }.map { laneNames[$0] } }
    }
}

/// Indices of the lanes that can take a branch leaving at `turn` degrees (positive right), by the route.md matching rules
/// (best tier first); nil if none match. `ramp`: the branch is a ramp that the approach is not (a straight ramp has no side).
public func laneIndices(_ lanes: [[String]], turn: Double, ramp: Bool) -> [Int]? {
    guard let tiers = laneTiers(ramp ? "off ramp" : "turn", modifier(turn)),
          let tier = tiers.first(where: { t in lanes.contains { !Set($0).isDisjoint(with: t) } }) else { return nil }
    return lanes.indices.filter { !Set(lanes[$0]).isDisjoint(with: tier) }
}
