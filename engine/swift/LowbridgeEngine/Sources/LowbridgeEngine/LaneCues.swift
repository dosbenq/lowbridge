// Lane cues beyond the painted turn lanes (route.md "Lane cues", 1.17): which side to turn from where the map has a lane count but
// no turn:lanes, which side to move to after a turn when the next one comes at once, and lanes that leave or end while the route
// goes straight on.
import Foundation

/// Where the approach to a turn has no turn:lanes: the side of the road the turn is made from, by the rules of the road.
public struct LaneAdvice: Codable, Equatable {
    public var side: String             // "left" or "right"
    public var lanes: Int               // lanes going this way on the approach, a shared centre turn lane not counted
    public var center_turn_lane: Bool   // left turns only: the road has a shared centre turn lane
    public init(side: String, lanes: Int, center_turn_lane: Bool) { (self.side, self.lanes, self.center_turn_lane) = (side, lanes, center_turn_lane) }
}

/// Lanes that a driver going straight on has to be out of: they turn off or exit ("turns_off") or merge away ("ends").
public struct LaneTrap: Codable, Equatable {
    public var distance_m: Double       // from the route start to where the lanes leave the route
    public var geometry_index: Int      // and the same place in the route's geometry
    public var location: Coordinate
    public var kind: String             // "turns_off" or "ends"
    public var side: String             // "left" or "right"
    public var count: Int               // how many lanes, counted from that side
    public var lanes: [[String]]        // all the lanes there, left to right, as indications (graph.md LANES)
    public init(distance_m: Double, geometry_index: Int, location: Coordinate, kind: String, side: String, count: Int, lanes: [[String]]) {
        (self.distance_m, self.geometry_index, self.location) = (distance_m, geometry_index, location)
        (self.kind, self.side, self.count, self.lanes) = (kind, side, count, lanes)
    }
}

/// A turn soon after another is set up by the lane taken at the first one.
public let nextTurnWindowM = 400.0
/// "After the turn, move left" is said when the next turn, to the other side, is this close.
let afterTurnM = 40.0...250.0
let trapApartM = 150.0

/// The side of the road a maneuver is made from, nil when it has none (straight on, a slight turn, a U-turn, a roundabout).
/// `forks`: also keep and fork, whose own instruction already names the side.
func sideTaken(_ m: Maneuver, forks: Bool = true) -> String? {
    let mod = m.modifier ?? ""
    switch m.type {
    case "turn", "end of road": if mod.hasPrefix("slight") { return nil }
    case "on_ramp", "off_ramp": break
    case "keep", "fork": if !forks { return nil }
    default: return nil
    }
    return mod.hasSuffix("left") ? "left" : mod.hasSuffix("right") ? "right" : nil
}

/// The next maneuver that asks something of the driver, and how far after maneuver `k` it is.
private func nextAsked(_ mans: [Maneuver], _ k: Int) -> (m: Maneuver, gap_m: Double)? {
    guard k + 1 < mans.count else { return nil }
    var j = k + 1, gap = mans[k].distance_m
    while j + 1 < mans.count && mans[j].type == "continue" { gap += mans[j].distance_m; j += 1 }
    return (mans[j], gap)
}

/// Fills `lane_advice` and `lane_after` on the maneuvers.
func applyLaneCues(_ g: Graph, _ mans: inout [Maneuver], _ pieces: [(e: Int, pts: [LL], part: Double)], _ startIdx: [Int]) {
    for k in mans.indices {
        guard let side = sideTaken(mans[k], forks: false), let i = startIdx.firstIndex(of: mans[k].geometry_index), i > 0, i < pieces.count else { continue }
        let a = pieces[i - 1].e
        if mans[k].lane_guidance == nil && g.turnLanes(a).isEmpty {  // turn:lanes that do not match say something else: no advice then
            let n = g.lanesTag(a), center = side == "left" && g.bothWaysTag(a) > 0
            if n >= 2 || (n == 1 && center) { mans[k].lane_advice = LaneAdvice(side: side, lanes: n, center_turn_lane: center) }
        }
        if let next = nextAsked(mans, k), afterTurnM.contains(next.gap_m), let want = sideTaken(next.m), want != side,
           next.m.lane_guidance.map({ laneSideNeeded($0) != "any" }) ?? true, g.corridorLanes(pieces[i].e) >= 2 {
            mans[k].lane_after = want
        }
    }
}

/// The lanes of `pieces` that leave or end while the route goes straight on, in route order.
func laneTraps(_ g: Graph, _ mans: [Maneuver], _ pieces: [(e: Int, pts: [LL], part: Double)], _ startIdx: [Int]) -> [LaneTrap] {
    let asked = Set(mans.filter { $0.type != "continue" }.map(\.geometry_index))
    var out: [LaneTrap] = [], along = 0.0
    for j in 0..<max(pieces.count - 1, 0) {
        let a = pieces[j].e, b = pieces[j + 1].e
        along += g.lengthM(a) * pieces[j].part
        guard g.wayId(a) != g.wayId(b), !asked.contains(startIdx[j + 1]), g.turnLanes(b).isEmpty,
              let lanes = g.approachLanes(a), lanes.count >= 2, pieces[j].pts.count > 1, pieces[j + 1].pts.count > 1 else { continue }
        let back: [LL] = pieces[j].pts.reversed(), ahead = pieces[j + 1].pts
        func leaving(_ pts: [LL]) -> Double { bearing(pts[0], pts.dropFirst().first { dist(pts[0], $0) >= 20 } ?? pts[pts.count - 1]) }
        let turn = angle(leaving(ahead) - (leaving(back) + 180))
        guard abs(turn) < 30 else { continue }
        func ends(_ l: [String]) -> Bool { !l.isEmpty && l.allSatisfy { $0.hasPrefix("merge_to") } }
        func leaves(_ l: [String]) -> Bool {
            if l.isEmpty || l.contains("through") || l.contains("none") || l.contains(where: { $0.hasPrefix("merge_to") }) { return false }
            return !(turn > 5 && l.contains("slight_right")) && !(turn < -5 && l.contains("slight_left"))  // a lane that bends with the road
        }
        func run(_ test: ([String]) -> Bool) -> (left: Int, right: Int) {
            (lanes.prefix(while: test).count, lanes.reversed().prefix(while: test).count)
        }
        var found: (kind: String, side: String, count: Int)?
        let merging = run(ends), off = run(leaves)
        if merging.right > 0 && merging.left == 0 { found = ("ends", "right", merging.right) }
        else if merging.left > 0 && merging.right == 0 { found = ("ends", "left", merging.left) }
        else if (off.left > 0) != (off.right > 0), off.left + off.right < lanes.count {
            // Only where the road loses a lane for the driver going on: a turn pocket added beside the through lanes traps nobody.
            let v = g.target(a)
            let junction = g.outEdges(v).contains { $0 != b && g.target($0) != g.source(a) }
            if junction, let before = lanesBefore(g, pieces, j), before > lanes.filter({ !leaves($0) }).count {
                found = ("turns_off", off.left > 0 ? "left" : "right", off.left + off.right)
            }
        }
        guard let f = found, along > 40 else { continue }
        if let last = out.last, last.side == f.side, along - last.distance_m < trapApartM { continue }
        let p = g.coord(node: g.target(a))
        out.append(LaneTrap(distance_m: (along * 10).rounded() / 10, geometry_index: startIdx[j + 1],
                            location: Coordinate(lat: (p.lat * 1e6).rounded() / 1e6, lon: (p.lon * 1e6).rounded() / 1e6),
                            kind: f.kind, side: f.side, count: f.count, lanes: lanes))
    }
    return out
}

/// Lanes that go on ahead just before the tagged stretch ending with piece `j`: nil when the map does not say.
private func lanesBefore(_ g: Graph, _ pieces: [(e: Int, pts: [LL], part: Double)], _ j: Int) -> Int? {
    let a = pieces[j].e, way = g.wayId(a), masks = g.turnLanes(a), link = g.flags(a) & EdgeFlag.link
    var k = j - 1
    while k >= 0 && (g.wayId(pieces[k].e) == way || g.turnLanes(pieces[k].e) == masks) { k -= 1 }
    guard k >= 0 else { return nil }
    let p = pieces[k].e
    guard g.flags(p) & EdgeFlag.link == link else { return nil }
    let marked = g.turnLanes(p)
    // through (bit 0), none (bit 10) or unmarked (no bit) go on ahead
    let n = marked.isEmpty ? g.lanesTag(p) : marked.filter { $0 == 0 || $0 & 0x0401 != 0 }.count
    return n > 0 ? n : nil
}

/// A lane that leaves or ends on a moment's own side inside its window: the advice starts only past it, so "right lane from
/// 0.5 mi" is never said over a right lane that the driver is being warned out of.
func startAfterTraps(_ moments: [LaneMoment], _ mans: [Maneuver], _ traps: [LaneTrap]) -> [LaneMoment] {
    moments.map { moment in
        let at = mans[..<moment.maneuver_index].reduce(0) { $0 + $1.distance_m }
        let clear = traps.filter { $0.side == moment.side && $0.distance_m < at }.map { at - $0.distance_m }.min() ?? .infinity
        guard clear < moment.start_before_m else { return moment }
        var out = moment
        out.start_before_m = (clear / 10).rounded(.down) * 10
        out.lanes_from_m = out.lanes_from_m.map { min($0, out.start_before_m) }
        out.phrase = "\(lanePhrase(out.target_lanes, of: out.lane_count)) from \(distancePhrase(out.start_before_m))"
        return out
    }
}
