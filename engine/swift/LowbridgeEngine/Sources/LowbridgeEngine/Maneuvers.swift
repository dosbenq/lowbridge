// Maneuver list and instruction text for a route (route.md "Maneuver", LB-026).
import Foundation

/// Path pieces: (edge, polyline, fraction of the edge used); startIdx: index of each piece's first point in coords.
func maneuvers(_ g: Graph, _ pieces: [(e: Int, pts: [LL], part: Double)], _ startIdx: [Int], _ coords: [LL], costs: EdgeCosts?,
               turnMs: [Int64]? = nil, partly: PartlyLoaded? = nil) -> [Maneuver] {
    func lastBearing(_ pts: [LL]) -> Double { pts.count > 1 ? bearing(pts[pts.count - 2], pts[pts.count - 1]) : 0 }
    func firstBearing(_ pts: [LL]) -> Double { pts.count > 1 ? bearing(pts[0], pts[1]) : 0 }
    var cls: [UInt8] = []  // road class after each maneuver (255: none)
    func mk(_ type: String, _ mod: String?, _ i: Int, _ before: Double, _ after: Double, _ e: Int?) -> Maneuver {
        let l = e.map { g.label($0) } ?? (name: "", ref: "", destination: "", exitRef: "")
        let s = e.map { g.signs($0) } ?? (ref: "", street: "")
        let idx = i < startIdx.count ? startIdx[i] : coords.count - 1
        cls.append(e.map { g.roadClass($0) } ?? 255)
        return Maneuver(type: type, modifier: mod, location: Coordinate(lat: (coords[idx].lat * 1e6).rounded() / 1e6, lon: (coords[idx].lon * 1e6).rounded() / 1e6),
                        geometry_index: idx, bearing_before_deg: before, bearing_after_deg: after, distance_m: 0, duration_s: 0,
                        street_name: l.name, ref: withoutHistoric(l.ref), destination: l.destination.isEmpty ? s.street : l.destination, destination_ref: withoutHistoric(s.ref),
                        exit_ref: ["off_ramp", "fork", "keep"].contains(type) ? firstExitRef(l.exitRef) : "", roundabout_exit: nil, instruction: "", road: "",
                        distance_before_m: 0, lane_guidance: nil)
    }
    var mans = [mk("depart", nil, 0, 0, firstBearing(pieces[0].pts), pieces[0].e)]
    var inRoundabout: Int? = nil  // index of the open roundabout maneuver
    var tees: [Int: Double] = [:]  // turns at the end of a road: geometry_index -> bearing after (a turn merged away no longer matches)
    var came: [Int: Int] = [:]  // geometry_index -> the edge driven up to it
    for i in 0..<pieces.count {
        let e = pieces[i].e
        if i > 0 {
            let a = pieces[i - 1].e, fa = g.flags(a), fb = g.flags(e)
            if i < startIdx.count { came[startIdx[i]] = a }
            var before = lastBearing(pieces[i - 1].pts), after = firstBearing(pieces[i].pts)
            let turn = angle(after - before)
            let v = g.target(a)
            // Other ways out of the junction (not the one taken, not straight back).
            let alts = g.outEdges(v).filter { $0 != e && g.target($0) != g.source(a) }
            let altTurns = alts.map { angle(firstBearing(g.shape($0)) - before) }
            let rbA = fa & EdgeFlag.roundabout != 0, rbB = fb & EdgeFlag.roundabout != 0
            let lkA = fa & EdgeFlag.link != 0, lkB = fb & EdgeFlag.link != 0
            let la = g.label(a), lb = g.label(e)
            let refsA = Set(la.ref.split(separator: ";")), refsB = Set(lb.ref.split(separator: ";"))
            let sameRoad = (!la.name.isEmpty && la.name == lb.name) || !refsA.isDisjoint(with: refsB)
                || (la.name + la.ref + lb.name + lb.ref).isEmpty
            var mod = modifier(turn)
            var type: String? = nil
            if rbA && rbB {
                if let k = inRoundabout { mans[k].roundabout_exit! += alts.filter { g.flags($0) & EdgeFlag.roundabout == 0 }.count }
            } else if rbA {
                if let k = inRoundabout {  // exit: count it and name the road taken out
                    mans[k].roundabout_exit! += 1
                    let s = g.signs(e)
                    (mans[k].street_name, mans[k].ref, mans[k].destination, mans[k].destination_ref) =
                        (lb.name, withoutHistoric(lb.ref), lb.destination.isEmpty ? s.street : lb.destination, withoutHistoric(s.ref))
                    cls[k] = g.roadClass(e)
                }
                inRoundabout = nil
            } else if rbB {
                type = "roundabout"
            } else if mod == "uturn" {
                type = "u_turn"
            } else if !lkA && lkB {
                // A ramp is left at a shallow angle. A sharp turn onto one from a trunk road (two left-turn lanes onto an interstate) is a turn, not an exit.
                type = g.roadClass(a) <= 1 && abs(turn) < 45 ? "off_ramp" : "on_ramp"
            } else if lkA && !lkB {
                // The same at the other end: a 90 degree turn off a ramp onto a trunk road is not a merge (and must not mark the through lanes).
                type = g.roadClass(e) <= 1 && abs(turn) < 45 ? "merge" : (abs(turn) < 20 ? "continue" : "turn")
            } else if abs(turn) < 45 && altTurns.contains(where: { abs($0) < 45 }) {
                // Staying on the road past a ramp, or past a smaller road that branches off at a sharper angle, is
                // silent; a real split (I-40 / I-85) is a keep.
                let close = zip(alts, altTurns).filter { abs($0.1) < 45 }
                let onlyRamps = close.allSatisfy { g.flags($0.0) & EdgeFlag.link != 0 }
                let minor = close.allSatisfy { (g.flags($0.0) & EdgeFlag.link != 0 || g.roadClass($0.0) > g.roadClass(e)) && abs(turn) <= abs($0.1) }
                // Both ways round a tram island or a traffic island meet again at once: nothing to choose.
                let island = { sameRoad && close.allSatisfy { x in
                    (g.label(x.0).name.isEmpty || g.label(x.0).name == lb.name) && g.flags(x.0) & EdgeFlag.link == 0 && rejoins(g, x.0, from: v, after: a, pieces[i...].map(\.e)) } }
                type = lkA ? "fork" : (sameRoad && ((abs(turn) < 20 && onlyRamps) || minor) || island() ? nil : "keep")
            } else if lkA {
                type = nil
            } else if sameRoad {
                type = alts.isEmpty || abs(turn) < 45 ? nil : "turn"
            } else {
                type = abs(turn) < 20 ? "continue" : "turn"
                // A rounded corner can look straight over its last/first few metres. Only reconsider
                // a name change when the street we came on actually goes on ahead as another arm.
                if type == "continue", !alts.isEmpty, !la.name.isEmpty, !lb.name.isEmpty {
                    let approach = (heading(pieces[i - 1].pts.reversed(), 20) + 180).truncatingRemainder(dividingBy: 360)
                    let departure = heading(pieces[i].pts, 20)
                    let bend = angle(departure - approach)
                    if (45..<140).contains(abs(bend)), alts.contains(where: {
                        g.label($0).name == la.name && abs(angle(heading(g.shape($0), 20) - approach)) < 30
                    }) {
                        type = "turn"; mod = modifier(bend)
                        before = approach; after = departure
                    }
                }
            }
            if let t = type {
                var m = mk(t, mod, i, before, after, e)
                // The exit number is the junction's, so both arms of a fork carry it. It names this arm only when this one is
                // signed and the other arm with that number is not; otherwise "keep left to take exit 176A" may be the way past it.
                if t == "fork" && !m.exit_ref.isEmpty {
                    let twins = alts.filter { firstExitRef(g.label($0).exitRef) == m.exit_ref }
                    let signed = { (x: Int) in !(g.label(x).destination + g.signs(x).ref + g.signs(x).street).isEmpty }
                    if !twins.isEmpty && (!signed(e) || twins.contains(where: signed)) { m.exit_ref = "" }
                }
                if t == "keep" || t == "fork" || (t == "off_ramp" && abs(turn) < 45) {  // side relative to the nearest other branch
                    let other = altTurns.filter { abs($0) < 45 }.min { abs($0 - turn) < abs($1 - turn) } ?? 0
                    m.modifier = turn < other ? "slight_left" : "slight_right"
                }
                if t == "roundabout" { m.roundabout_exit = 0; inRoundabout = mans.count }
                // A named street (not a ramp, motorway or service road) that stops in a T: the turn there is "at the end of the road".
                if t == "turn" && (mod == "left" || mod == "right") && !lkA && !lkB && (1...7).contains(g.roadClass(a))
                    && !(la.name + la.ref).isEmpty && roadEnds(g, a, partly: partly) { tees[m.geometry_index] = m.bearing_after_deg }
                mans.append(m)
            }
        }
        let part = pieces[i].part
        mans[mans.count - 1].distance_m += g.lengthM(e) * part
        mans[mans.count - 1].duration_s += (Double(costs?.wt[e] ?? g.weightMs(e)) * part + Double(turnMs?[i] ?? 0)) / 1000  // a turn counts in the maneuver it starts
    }
    mans.append(mk("arrive", nil, pieces.count, lastBearing(pieces.last!.pts), 0, nil))
    collapseTiny(&mans, &cls, rightHand: !leftHandCountries.contains((g.metadata["country"] as? String ?? "US").uppercased()))
    for k in mans.indices {
        let hints = signRefs(mans[k].destination_ref) + (mans[k].type == "merge" ? signRefs(mans[k - 1].destination_ref) : [])
        mans[k].road = roadName(mans[k], motorway: cls[k] == 0, hints: hints)
    }
    var k = 1  // continuing straight onto an unnamed road or the road already driven says nothing: fold it back
    while k < mans.count - 1 {
        guard mans[k].type == "continue", mans[k].road.isEmpty || sameButDirection(mans[k].road, mans[k - 1].road) else { k += 1; continue }
        mans[k - 1].distance_m += mans[k].distance_m; mans[k - 1].duration_s += mans[k].duration_s
        mans.remove(at: k)
    }
    for k in mans.indices {
        mans[k].distance_m = (mans[k].distance_m * 10).rounded() / 10
        mans[k].duration_s = (mans[k].duration_s * 10).rounded() / 10
        mans[k].distance_before_m = k > 0 ? mans[k - 1].distance_m : 0
    }
    for k in mans.indices {  // an unsigned on-ramp is named by the road it merges into
        let next = mans[k].type == "on_ramp" ? mergeAhead(mans, k) : ""
        let prefer = mans[(k + 1)...].prefix(2).flatMap { [$0.road] + signRefs($0.destination_ref) }  // the road the ramp joins says which direction is meant
        // "Stay on" only for the road the last instruction named and the car is still on (not a ramp of it).
        let stays = k > 0 && came[mans[k].geometry_index].map { a in
            let l = g.label(a)
            return g.flags(a) & EdgeFlag.link == 0 && carries(l.name, signRefs(l.ref), mans[k].road)
                && carries(mans[k - 1].road, mans[k - 1].road.components(separatedBy: " / "), mans[k].road)
        } == true
        mans[k].instruction = instruction(mans[k], ahead: next, prefer: prefer, stays: stays)
        if mans[k].type == "turn" && tees[mans[k].geometry_index] == mans[k].bearing_after_deg {
            mans[k].instruction = "At the end of the road, " + mans[k].instruction.prefix(1).lowercased() + mans[k].instruction.dropFirst()
        }
        mans[k].lane_guidance = laneGuidance(g, mans[k], pieces, startIdx)
    }
    applyLaneLookahead(&mans)  // LB-067: preferred lanes set up the next maneuver
    applyLaneCues(g, &mans, pieces, startIdx)  // 1.17
    return mans
}

/// Direction of a polyline from its first point, `reach` metres out (its first segment at least).
private func heading(_ pts: [LL], _ reach: Double) -> Double {
    bearing(pts[0], pts.dropFirst().first { dist(pts[0], $0) >= reach } ?? pts[pts.count - 1])
}

/// Does the road driven on edge `a` stop in a T: a road leaving to the left and to the right, and none going on ahead?
/// Every road at the junction counts, whichever way it may be driven: a one-way street ahead that flows towards the car is
/// missing from the edges out, but the driver sees it. So does a crossroad piece under 40 m followed by a road going on
/// (a staggered junction). In a graph joined from cells, false wherever a road may not be loaded. Roads the graph never
/// holds (private, no access, tracks) are roads the driver cannot go on along.
func roadEnds(_ g: Graph, _ a: Int, partly: PartlyLoaded? = nil) -> Bool {
    /// The roads at node u, each as a polyline leaving u.
    func roads(_ u: Int) -> [(e: Int, other: Int, pts: [LL])] {
        g.outEdges(u).map { ($0, g.target($0), g.shape($0)) }
            + (Int(g.revFirst[u])..<Int(g.revFirst[u + 1])).map { let e = Int(g.revEdge[$0]); return (e, g.source(e), g.shape(e).reversed()) }
    }
    let v = g.target(a), back: [LL] = g.shape(a).reversed()
    if partly?.mayMiss(v, g.coord(node: v)) == true { return false }
    let ahead = [1.0, 20].map { angle(heading(back, $0) + 180) }  // at the junction and a car's approach to it
    var left = false, right = false
    for r in roads(v) {
        for h in ahead {
            for reach in [1.0, 20] {
                let t = angle(heading(r.pts, reach) - h)
                if abs(t) < 60 { return false }
                if abs(t) <= 120 { if t < 0 { left = true } else { right = true } }
            }
        }
        if g.lengthM(r.e) < 40 && r.other != v && r.other != g.source(a) {
            if partly?.mayMiss(r.other, g.coord(node: r.other)) == true { return false }
            if roads(r.other).contains(where: { s in s.other != v && ahead.contains { abs(angle(heading(s.pts, 20) - $0)) < 45 } }) { return false }
        }
    }
    return left && right
}

/// Does the road starting on edge `x` at node `from`, reached over `after`, come back to the route (`ahead`, its edges from
/// the same node) within `islandM`, by turns a car may make? Restrictions with a time or vehicle condition count as banned
/// here: the side is then still said.
func rejoins(_ g: Graph, _ x: Int, from: Int, after: Int, _ ahead: [Int]) -> Bool {
    var on: [Int: Int?] = [:], run = 0.0  // node of the route -> the route's next edge from it
    for (k, e) in ahead.enumerated() {
        run += g.lengthM(e)
        if run > islandM { break }
        on.updateValue(k + 1 < ahead.count ? ahead[k + 1] : nil, forKey: g.target(e))
    }
    func legal(_ path: [Int], _ next: Int) -> Bool {
        !g.bansTurn(path[path.count - 1], next, before: { k in k < path.count ? path[path.count - 1 - k] : nil })
    }
    guard legal([after], x) else { return false }
    var todo = [(path: [after, x], d: g.lengthM(x))], seen: Set<Int> = [from]
    while let (path, d) = todo.popLast() {
        let e = path[path.count - 1], n = g.target(e)
        if d > islandM { continue }
        if let next = on[n] { if next.map({ legal(path, $0) }) ?? true { return true } }
        guard seen.insert(n).inserted else { continue }
        todo += g.outEdges(n).filter { g.target($0) != g.source(e) && legal(path, $0) }.map { (path: path + [$0], d: d + g.lengthM($0)) }
    }
    return false
}
let islandM = 120.0

/// The same street name, but for a leading compass word: "West Carver Street" runs on as "East Carver Street", "Broadway"
/// as "North Broadway". Where only one of the two words is left without it, the word must be added or dropped and the rest
/// must be a name: "North Street" and "South Street" stay two streets, and so do "North Street" and "Street".
func sameButDirection(_ a: String, _ b: String) -> Bool {
    let compass = ["North", "South", "East", "West"]
    func bare(_ s: String) -> String {
        let w = s.split(separator: " ")
        return w.count > 2 && compass.contains(String(w[0])) ? w.dropFirst().joined(separator: " ") : s
    }
    if bare(a) == bare(b) { return true }
    let (short, long) = a.count < b.count ? (a, b) : (b, a)
    let generic: Set<String> = ["Avenue", "Boulevard", "Circle", "Court", "Drive", "End", "Highway", "Lane", "Loop", "Parkway", "Path",
                                "Pike", "Place", "Road", "Run", "Side", "Square", "Street", "Terrace", "Trail", "Way"]
    return !generic.contains(short) && compass.contains { long == $0 + " " + short }
}

/// Is a road with this name and these refs the one read as `road`: the same name, or every ref in `road` is among them.
func carries(_ name: String, _ refs: [String], _ road: String) -> Bool {
    func bare(_ r: String) -> String { r.replacingOccurrences(of: " [NSEW]$", with: "", options: .regularExpression) }
    guard !road.isEmpty else { return false }
    let has = Set(refs.map(bare))
    return sameButDirection(name, road) || road.components(separatedBy: " / ").allSatisfy { has.contains(bare($0)) }
}

/// The road the on-ramp at `k` leads to: that of the merge it ends in, over ramp splits and unnamed pieces, within 1.5 km.
/// "" when it reaches a named road another way, or no merge.
func mergeAhead(_ mans: [Maneuver], _ k: Int) -> String {
    var run = 0.0
    for j in mans.indices.dropFirst(k + 1) {
        run += mans[j - 1].distance_m
        let m = mans[j]
        if run > 1500 { break }
        if m.type == "merge" { return m.road }
        guard m.type == "fork" || (m.road.isEmpty && ["turn", "keep", "continue"].contains(m.type)) else { break }
    }
    return ""
}

/// The tagged ref list without historic routes ("US 99 Hist", "Historic US 66"): no sign a driver follows, so never read or shown.
func withoutHistoric(_ refs: String) -> String {
    let all = refs.split(separator: ";")
    let kept = all.filter { $0.range(of: #"\bhist(oric|orical|\.)?(?![a-z])"#, options: [.regularExpression, .caseInsensitive]) == nil }
    return kept.count == all.count ? refs : kept.joined(separator: ";").trimmingCharacters(in: .whitespaces)
}

/// Signed turn angle in (-180, 180].
func angle(_ d: Double) -> Double { d > 180 ? d - 360 : d <= -180 ? d + 360 : d }

/// A turn or name change followed within 30 m by another (crossing a median, a short unnamed connector) is one
/// maneuver. A jog (left then right) stays two.
func collapseTiny(_ mans: inout [Maneuver], _ cls: inout [UInt8], rightHand: Bool = true) {
    let kinds: Set<String> = ["turn", "continue", "u_turn"]
    var k = 1
    while k + 2 < mans.count {  // b is never arrive
        let a = mans[k], b = mans[k + 1]
        let ta = angle(a.bearing_after_deg - a.bearing_before_deg), tb = angle(b.bearing_after_deg - b.bearing_before_deg)
        guard a.distance_m < 30, kinds.contains(a.type), kinds.contains(b.type),
              a.type == "continue" || b.type == "continue" || (ta < 0) == (tb < 0) else { k += 1; continue }
        // A U-turn across a median is two turns toward the middle of the road (two lefts, driving on the right). Two turns the
        // other way round a corner stay two: "make a U-turn" there would send the driver back the way they came.
        if abs(ta + tb) >= 170 && a.type != "continue" && b.type != "continue" && (ta > 0) == rightHand && (tb > 0) == rightHand { k += 1; continue }
        var m = b
        let mod = abs(ta + tb) >= 170 ? "uturn" : modifier(angle(b.bearing_after_deg - a.bearing_before_deg))
        m.type = mod == "uturn" ? "u_turn" : mod == "straight" ? "continue" : "turn"
        m.modifier = mod
        (m.location, m.geometry_index, m.bearing_before_deg) = (a.location, a.geometry_index, a.bearing_before_deg)
        m.distance_m += a.distance_m; m.duration_s += a.duration_s
        mans[k] = m; mans.remove(at: k + 1); cls.remove(at: k)
    }
}

func modifier(_ t: Double) -> String {
    let a = abs(t), side = t < 0 ? "left" : "right"
    if a < 20 { return "straight" }
    if a < 60 { return "slight_" + side }
    if a < 140 { return side }
    if a < 170 { return "sharp_" + side }
    return "uturn"
}

/// "I 40" -> "I-40", "US 70 Business West" -> "US-70 Business W".
func formatRef(_ s: String) -> String {
    var r = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^([A-Z]{1,3}) (?=\d)"#, with: "$1-", options: .regularExpression)
    for (w, c) in [("North", "N"), ("South", "S"), ("East", "E"), ("West", "W")] where r.hasSuffix(" " + w) {
        r = String(r.dropLast(w.count)) + c
    }
    return r
}
func signRefs(_ s: String) -> [String] { s.split(separator: ";").map { formatRef(String($0)) }.filter { !$0.isEmpty } }
func signList(_ s: String) -> String { s.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " / ") }

/// What the driver reads for the road taken: motorways by ref, other roads by name, else ref. A ref gets a
/// direction only from a sign (`destination:ref` "I 40 East" on this or the previous maneuver).
func roadName(_ m: Maneuver, motorway: Bool, hints: [String]) -> String {
    let refs = signRefs(m.ref).map { r -> String in
        // A sign listing both ways ("I 90 East;I 90 West") does not say which one is taken: the road goes without a direction.
        let ways = Set(hints.filter { $0.hasPrefix(r + " ") && $0.count == r.count + 2 })
        return ways.count == 1 ? ways.first! : r
    }.joined(separator: " / ")
    return motorway && !refs.isEmpty ? refs : m.street_name.isEmpty ? refs : m.street_name
}

/// A sign over a split lists a road in both directions ("I-105 E / I-105 W"); the instruction names the one the car takes:
/// the direction the next maneuvers go on, else (not known) the road once without a direction.
func chooseDirections(_ refs: [String], prefer: [String]) -> [String] {
    func parts(_ r: String) -> (base: String, dir: String) {
        guard let sp = r.lastIndex(of: " "), r[r.index(after: sp)...].count == 1, "NSEW".contains(r[r.index(after: sp)...]) else { return (r, "") }
        return (String(r[..<sp]), String(r[r.index(after: sp)...]))
    }
    var out: [String] = []
    for r in refs {
        let p = parts(r)
        let same = refs.filter { parts($0).base == p.base }
        if same.count < 2 { out.append(r); continue }
        guard !out.contains(where: { parts($0).base == p.base }) else { continue }
        out.append(same.first { prefer.contains($0) } ?? p.base)
    }
    return out
}

/// "1E;1" (one exit signed twice) is read as its first number.
func firstExitRef(_ s: String) -> String {
    s.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
}

func instruction(_ m: Maneuver, ahead: String = "", prefer: [String] = [], stays: Bool = false) -> String {
    let onto = m.road.isEmpty ? "" : " onto \(m.road)"
    let along = stays ? " to stay on \(m.road)" : onto  // a turn or keep that leaves the driver on the same road
    let refs = chooseDirections(signRefs(m.destination_ref), prefer: prefer).joined(separator: " / "), dest = signList(m.destination)
    let sign = (refs.isEmpty ? "" : " for \(refs)") + (dest.isEmpty ? "" : " toward \(dest)")
    let mod = m.modifier ?? "straight", side = mod.hasSuffix("left") ? "left" : "right"
    switch m.type {
    case "depart":
        let names = ["north", "northeast", "east", "southeast", "south", "southwest", "west", "northwest"]
        return "Head \(names[Int((m.bearing_after_deg + 22.5) / 45) % 8])" + (m.road.isEmpty ? "" : " on \(m.road)")
    case "arrive": return "Destination ahead"  // shown while still driving to it; the voice says "You have arrived" (VoicePrompt.arrivalLine)
    case "u_turn": return "Make a U-turn" + onto
    case "turn":  // "bear" for a slight turn, as drivers in the US say it
        if mod.hasPrefix("slight") { return "Bear \(side)" + along }
        if mod.hasPrefix("sharp") { return "Make a sharp \(side)" + along }
        return "Turn \(mod.replacingOccurrences(of: "_", with: " "))" + along
    case "keep", "fork":
        return "Keep \(side)" + (m.type == "fork" ? " at the fork" : "") + (m.exit_ref.isEmpty ? "" : " to take exit \(m.exit_ref)") + (sign.isEmpty ? (m.type == "keep" && m.exit_ref.isEmpty ? along : onto) : sign)
    case "merge": return "Merge" + onto
    case "on_ramp":
        // A signed ramp is named by its sign; an unsigned one by the road it leads to: "the NC-147 ramp".
        var name = sign.isEmpty ? (ahead.isEmpty ? m.road : ahead) : ""
        if name.hasPrefix("The ") { name.removeFirst(4) }
        let ramp = name.isEmpty ? "the ramp" : "the \(name) ramp"
        let verb = mod == "straight" ? "Take \(ramp)" : mod.hasPrefix("slight") ? "Take \(ramp) on the \(side)" : "Turn \(side) onto \(ramp)"
        return verb + sign
    case "off_ramp": return (m.exit_ref.isEmpty ? "Take the exit" : "Take exit \(m.exit_ref)") + (sign.isEmpty ? onto : sign)
    case "roundabout":
        if m.roundabout_exit == 0 { return "Enter the roundabout" + onto }  // the destination is on it: no exit is reached
        let n = m.roundabout_exit ?? 1, sfx = n % 10 == 1 && n != 11 ? "st" : n % 10 == 2 && n != 12 ? "nd" : n % 10 == 3 && n != 13 ? "rd" : "th"
        // The exit's sign as at a fork; a sign with no route number keeps the road's name before it.
        let exit = sign.isEmpty || (refs.isEmpty && dest == m.road) ? onto : (refs.isEmpty ? onto : "") + sign
        return "At the roundabout, take the \(n)\(sfx) exit" + exit
    default: return "Continue" + onto
    }
}
