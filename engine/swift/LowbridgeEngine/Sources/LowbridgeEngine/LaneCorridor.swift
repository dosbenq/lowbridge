// Lane corridor geometry for lane moments (route.md "Lane corridors", LB-066 / concept UI-1): lane strips, markings, gore
// and sign arrows for about 1 km before a freeway exit or fork (and the approach to a turn with turn:lanes), built from the
// OSM way geometry, `lanes` and `turn:lanes`. The lane-stage renderer (UI-3) draws it; the engine never decides colours.
import Foundation

public struct LaneCorridor: Codable, Equatable {
    public var maneuver_index: Int
    public var kind: String            // "exit" (a ramp off the road), "fork" (a split between roads, or keep) or "turn"
    public var level: String           // "full" (turn:lanes matched) or "count_only" (lanes only; target lanes are the likely ones)
    public var lane_width_m: Double
    public var approach_m: Double      // corridor length before the maneuver location
    public var after_m: Double         // along the route after it (0 for a turn)
    public var target_lanes: [Int]     // approach lanes at the junction, 0 = leftmost, that take the maneuver
    public var lanes: [CorridorLane]
    public var markings: [LaneMarking]
    public var gore: Gore?
    public var arrows: [LaneArrow]
    public var osm_way_ids: [UInt64]
}

public struct CorridorLane: Codable, Equatable {
    public var branch: String          // "approach", "route" (the branch taken) or "other" (the branch not taken)
    public var index: Int              // approach: lane at the junction, 0 = leftmost (a lane that starts or ends before it keeps counting); branch: 0 = leftmost
    public var target: Bool
    public var centerline: [[Double]]  // [lon, lat], in the direction of travel
    public var polygon: [[Double]]     // closed ring, [lon, lat]
}

public struct LaneMarking: Codable, Equatable {
    public var type: String            // "edge", "lane_line", "split_line", "gore_edge", "lane_end", "stop_line"
    public var style: String           // "solid" or "dashed" (3 m dash, 9 m gap)
    public var color: String           // paint: "white" or "yellow"
    public var line: [[Double]]
}

public struct Gore: Codable, Equatable {
    public var polygon: [[Double]]     // closed ring between the two branches, from where their edges part to the nose
    public var nose: [Double]          // [lon, lat]
}

public struct LaneArrow: Codable, Equatable {
    public var lane: Int
    public var indications: [String]
    public var active_indication: String?
    public var target: Bool
    public var at: [Double]            // [lon, lat], lane centre
    public var bearing_deg: Double
    public var distance_before_m: Double
}

extension Graph {
    /// OSM `lanes` of edge e in its direction (graph.md `EDGE_ATTRS` offset 14); 0 when unknown.
    public func lanesTag(_ e: Int) -> Int { Int(ld(rec(7, Int(ld(rec(4, e, 32, 16), UInt32.self)), 32, 14), UInt8.self)) }
    /// OSM `lanes:both_ways` of edge e: shared centre turn lanes (graph.md `EDGE_ATTRS` offset 26, graph 1.4; 0 in older files).
    public func bothWaysTag(_ e: Int) -> Int { Int(ld(rec(7, Int(ld(rec(4, e, 32, 16), UInt32.self)), 32, 26), UInt8.self)) }
    /// Lanes for corridor geometry: the turn:lanes count where tagged (it wins, graph.md), else `lanes`; 0 unknown.
    func corridorLanes(_ e: Int) -> Int { let t = turnLanes(e).count; return t > 0 ? t : lanesTag(e) }
}

// MARK: - geometry helpers (local metres, x east, y north)

typealias P2 = SIMD2<Double>
private func norm(_ v: P2) -> Double { (v * v).sum().squareRoot() }
private func smooth(_ t: Double) -> Double { let x = min(max(t, 0), 1); return x * x * (3 - 2 * x) }

private struct Local {
    let lat0, lon0, kx, ky: Double
    init(_ c: LL) { lat0 = c.lat; lon0 = c.lon; kx = 111_320 * cos(c.lat * .pi / 180); ky = 110_574 }
    func p(_ q: LL) -> P2 { P2((q.lon - lon0) * kx, (q.lat - lat0) * ky) }
    func ll(_ v: P2) -> [Double] { [((lon0 + v.x / kx) * 1e6).rounded() / 1e6, ((lat0 + v.y / ky) * 1e6).rounded() / 1e6] }
}

/// Points every `step` m along a polyline from distance a to b, with unit right-hand normals.
struct Stations {
    var s: [Double] = [], p: [P2] = [], n: [P2] = []
    var count: Int { s.count }
    init() {}
    init(_ pts: [P2], from a: Double, to b: Double, step: Double = 5) {
        var cum = [0.0]
        for i in 1..<max(pts.count, 1) { cum.append(cum[i - 1] + norm(pts[i] - pts[i - 1])) }
        guard pts.count > 1, b > a else { return }
        var k = 1, d = a
        while true {
            while k < pts.count - 1 && cum[k] < d { k += 1 }
            let seg = cum[k] - cum[k - 1], t = seg > 0 ? min(max((d - cum[k - 1]) / seg, 0), 1) : 0
            s.append(d); p.append(pts[k - 1] + (pts[k] - pts[k - 1]) * t)
            if d >= b { break }
            d = min(d + step, b)
        }
        for i in p.indices {
            let t = p[min(i + 1, p.count - 1)] - p[max(i - 1, 0)], l = norm(t)
            n.append(l > 0 ? P2(t.y / l, -t.x / l) : (n.last ?? P2(1, 0)))
        }
    }
    func at(_ i: Int, _ off: Double) -> P2 { p[i] + n[i] * off }
    func bearing(_ i: Int) -> Double {  // direction of travel, from the normal
        let d = atan2(-n[i].y, n[i].x) * 180 / .pi  // the normal of tangent (tx, ty) is (ty, -tx)
        return (d.rounded().truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }
}

private func distToPolyline(_ q: P2, _ pts: [P2]) -> Double {
    var best = Double.infinity
    for i in 1..<max(pts.count, 1) {
        let a = pts[i - 1], ab = pts[i] - a, l2 = (ab * ab).sum()
        let t = l2 > 0 ? min(max(((q - a) * ab).sum() / l2, 0), 1) : 0
        best = min(best, norm(q - (a + ab * t)))
    }
    return pts.count == 1 ? norm(q - pts[0]) : best
}

/// Douglas-Peucker, so straight freeway stretches cost two points.
private func simplify(_ pts: [P2], _ tol: Double = 0.1) -> [P2] {
    guard pts.count > 2 else { return pts }
    var keep = [Bool](repeating: false, count: pts.count); keep[0] = true; keep[pts.count - 1] = true
    var stack = [(0, pts.count - 1)]
    while let (a, b) = stack.popLast() {
        guard b > a + 1 else { continue }
        let ab = pts[b] - pts[a], l = norm(ab)
        var far = 0.0, idx = a
        for i in (a + 1)..<b {
            let v = pts[i] - pts[a]
            let d = l > 0 ? abs(ab.x * v.y - ab.y * v.x) / l : norm(v)
            if d > far { far = d; idx = i }
        }
        if far > tol { keep[idx] = true; stack.append((a, idx)); stack.append((idx, b)) }
    }
    return pts.indices.filter { keep[$0] }.map { pts[$0] }
}

// MARK: - corridors

/// Lane corridors for every lane moment on route r (filled when `options.lane_corridors` is true). Uses `edge_ids` to read
/// lanes per edge and the route geometry for the way's shape. A maneuver gets none when the lanes are unknown.
public func laneCorridors(_ g: Graph, _ r: Route, approachM: Double = 1000, afterM: Double = 300) -> [LaneCorridor] {
    let geo: [LL] = r.geometry.coordinates.map { (lat: $0[1], lon: $0[0]) }
    guard geo.count > 1, let eids = r.edge_ids, !eids.isEmpty else { return [] }
    var ends: [Int] = [], j = 0  // geometry index where each edge ends
    for e in eids {
        let c = g.coord(node: g.target(e))
        var k = j + 1
        while k < geo.count && !(abs(geo[k].lat - c.lat) < 2e-6 && abs(geo[k].lon - c.lon) < 2e-6) { k += 1 }
        if k < geo.count { j = k; ends.append(k) } else { ends.append(e == eids.last ? geo.count - 1 : -1) }
    }
    var cum = [0.0]
    for i in 1..<geo.count { cum.append(cum[i - 1] + dist(geo[i - 1], geo[i])) }
    var out: [LaneCorridor] = []
    for i in r.maneuvers.indices.dropFirst().dropLast() {
        if let c = CorridorBuilder(g: g, r: r, i: i, geo: geo, cum: cum, eids: eids, ends: ends, approachM: approachM, afterM: afterM)?.build() {
            out.append(c)
        }
    }
    return out
}

private struct CorridorBuilder {
    let g: Graph, m: Maneuver, i: Int
    let W = 3.6
    let kind: String, level: String
    let a: Int, t: Int                  // approach edge, first edge taken
    let N: Int, A: [Int], P: [Int]      // lanes at the junction; those that can take the maneuver (valid); targets (preferred)
    let side: Double                    // +1 right, -1 left, 0 straight
    let lg: LaneGuidance?
    let loc: Local
    let pts: [P2], sJ: Double           // route polyline in the window (local metres) and the junction's distance along it
    let edgeSpans: [(e: Int, from: Double, to: Double)]
    let sStart: Double, sEnd: Double, sAfter: Double
    let afterM: Double

    init?(g: Graph, r: Route, i: Int, geo: [LL], cum: [Double], eids: [Int], ends: [Int], approachM: Double, afterM: Double) {
        let m = r.maneuvers[i]
        guard m.type != "merge", m.type != "roundabout", let ka = ends.firstIndex(of: m.geometry_index), ka + 1 < eids.count else { return nil }
        self.g = g; self.m = m; self.i = i; self.afterM = afterM
        a = eids[ka]; t = eids[ka + 1]; lg = m.lane_guidance
        let mod = m.modifier ?? "straight"
        side = mod.hasSuffix("left") ? -1 : mod.hasSuffix("right") ? 1 : 0
        let split = ["off_ramp", "fork", "keep"].contains(m.type)
        guard split || lg != nil else { return nil }  // turns: only with turn:lanes (city turn bays come later)
        let link = { (e: Int) in g.flags(e) & EdgeFlag.link != 0 }
        kind = !split ? "turn" : link(t) && !link(a) ? "exit" : "fork"
        if let lg = lg {
            N = lg.lanes.count; A = lg.lanes.indices.filter { lg.lanes[$0].valid }; level = "full"
            let pref = lg.lanes.indices.filter { lg.lanes[$0].preferred }; P = pref.isEmpty ? A : pref  // LB-067 lookahead
        } else {
            N = g.corridorLanes(a)
            guard N >= 2, side != 0 else { return nil }
            let nT = g.corridorLanes(t), k = nT > 0 && nT < N ? nT : 1
            A = side > 0 ? Array((N - k)..<N) : Array(0..<k); P = A; level = "count_only"
        }
        guard N >= 1, !A.isEmpty else { return nil }
        // Window of the route polyline around the junction, in local metres.
        let jIdx = m.geometry_index, s0 = cum[jIdx] - approachM - 50, s1 = cum[jIdx] + afterM + 50
        let lo = max((cum.firstIndex { $0 >= s0 } ?? 0) - 1, 0), hi = min((cum.firstIndex { $0 > s1 } ?? cum.count - 1), cum.count - 1)
        let lf = Local(geo[jIdx]), pp = (lo...hi).map { lf.p(geo[$0]) }
        loc = lf; pts = pp
        var lc = [0.0]
        for k in 1..<pp.count { lc.append(lc[k - 1] + norm(pp[k] - pp[k - 1])) }
        sJ = lc[jIdx - lo]
        var spans: [(e: Int, from: Double, to: Double)] = []
        var prevEnd = 0.0
        for (k, e) in eids.enumerated() where ends[k] >= 0 {
            let endS = ends[k] - lo >= 0 ? (ends[k] - lo < lc.count ? lc[ends[k] - lo] : lc.last!) : -1
            if endS > 0 { spans.append((e, prevEnd, endS)) }
            prevEnd = max(endS, 0)
            if ends[k] > hi { break }
        }
        edgeSpans = spans
        // Approach: back to the previous maneuver or 1 km, and only over edges whose lane count is known.
        var start = max(0, sJ - approachM, sJ - m.distance_before_m)
        for sp in spans.reversed() where sp.to <= sJ + 0.01 {
            if g.corridorLanes(sp.e) == 0 { start = max(start, sp.to); break }
            if sp.from <= start { break }
        }
        sStart = start
        sEnd = kind == "turn" ? sJ - Self.setback(g, a, t) : sJ
        sAfter = kind == "turn" ? sJ : min(sJ + afterM, sJ + m.distance_m, lc.last!)
        guard sEnd - sStart >= 15 else { return nil }
    }

    /// Stop line distance before a turn's junction node: half the widest road crossed, plus 2 m (OSM nodes sit mid-junction).
    static func setback(_ g: Graph, _ a: Int, _ t: Int) -> Double {
        let v = g.target(a)
        let widths = g.outEdges(v).filter { g.target($0) != g.source(a) }.map { e -> Double in
            let n = g.lanesTag(e) + (g.twin(e).map { g.lanesTag($0) } ?? 0) + g.bothWaysTag(e)
            return Double(n > 0 ? n : 2) * 3.6 / 2
        }
        return min(max((widths.max() ?? 3.6) + 2, 4), 25)
    }

    func edgeAt(_ s: Double) -> Int { (edgeSpans.first { $0.to >= s - 0.01 } ?? edgeSpans.last!).e }

    /// Left edge of this direction's lanes, from the way: one-way roads are centred on it; a two-way way is the middle of
    /// both directions and the shared centre turn lane (lanes split by the twin's count, else even).
    func leftOffset(_ e: Int, _ n: Int) -> Double {
        guard let tw = g.twin(e) else { return -Double(n) * W / 2 }
        let back = g.corridorLanes(tw)
        return back > 0 ? Double(back + g.bothWaysTag(e) - n) * W / 2 : 0
    }

    func ring(_ l: [P2], _ r: [P2]) -> [[Double]] {
        let ring = simplify(l) + simplify(r).reversed()
        return (ring + [ring[0]]).map(loc.ll)
    }
    func line(_ p: [P2]) -> [[Double]] { simplify(p).map(loc.ll) }

    func build() -> LaneCorridor? {
        let st = Stations(pts, from: sStart, to: sEnd)
        guard st.count >= 3 else { return nil }
        var lanes: [CorridorLane] = [], marks: [LaneMarking] = [], arrows: [LaneArrow] = []
        let anchorLeft = side >= 0  // lanes keep their count from the side away from the maneuver; gains and drops are on its side
        // Raw lane bounds per station, by lane id.
        let ns = st.s.map { g.corridorLanes(edgeAt($0)) }.map { $0 > 0 ? $0 : N }
        let Ls = st.s.indices.map { leftOffset(edgeAt(st.s[$0]), ns[$0]) }
        func id(_ k: Int, _ n: Int) -> Int { anchorLeft ? k : k - (n - N) }
        let ids = st.s.indices.flatMap { [id(0, ns[$0]), id(ns[$0] - 1, ns[$0])] }
        let lo = min(ids.min()!, 0), hi = max(ids.max()!, N - 1)
        var lb = [[Double]](repeating: [], count: hi - lo + 1), rb = lb
        for q in st.s.indices {
            let first = id(0, ns[q]), L = Ls[q], R = Ls[q] + Double(ns[q]) * W
            for gid in lo...hi {
                let k = gid - first
                let (l, r) = k < 0 ? (L, L) : k >= ns[q] ? (R, R) : (L + Double(k) * W, L + Double(k + 1) * W)
                lb[gid - lo].append(l); rb[gid - lo].append(r)
            }
        }
        // Taper lane-count and offset changes over 40 m (moving average over 9 stations).
        func ma(_ v: [Double]) -> [Double] {
            v.indices.map { q in let w = max(q - 4, 0)...min(q + 4, v.count - 1); return w.map { v[$0] }.reduce(0, +) / Double(w.count) }
        }
        if Set(ns).count > 1 || Set(Ls).count > 1 { lb = lb.map(ma); rb = rb.map(ma) }
        let last = st.count - 1
        for gid in lo...hi {
            let li = gid - lo
            let w = st.s.indices.map { rb[li][$0] - lb[li][$0] }
            var q = 0
            while q < st.count {
                guard w[q] > 0.05 else { q += 1; continue }
                var e = q
                while e + 1 < st.count && w[e + 1] > 0.05 { e += 1 }
                if e > q {
                    let L = (q...e).map { st.at($0, lb[li][$0]) }, R = (q...e).map { st.at($0, rb[li][$0]) }
                    lanes.append(CorridorLane(branch: "approach", index: gid, target: P.contains(gid),
                                              centerline: line((q...e).map { st.at($0, (lb[li][$0] + rb[li][$0]) / 2) }), polygon: ring(L, R)))
                    if e < last, let f = (q...e).last(where: { w[$0] > W * 0.95 }) {  // lane drops before the junction
                        marks.append(LaneMarking(type: "lane_end", style: "solid", color: "white", line: line([st.at(f, lb[li][f]), st.at(f, rb[li][f])])))
                    }
                }
                q = e + 1
            }
        }
        // Lane lines between neighbours; the line between target and other lanes is solid over the last 70 m before a split.
        let oSet = otherLanes()
        let solidSplit = kind != "turn" && Set(A).isDisjoint(with: oSet)
        for gid in lo..<hi {
            let li = gid - lo
            func both(_ q: Int) -> Bool { rb[li][q] - lb[li][q] > 0.05 && rb[li + 1][q] - lb[li + 1][q] > 0.05 }
            let split = A.contains(gid) != A.contains(gid + 1)
            var run: [P2] = [], style = ""
            func flush() {
                if run.count > 1 { marks.append(LaneMarking(type: style == "solid" ? "split_line" : "lane_line", style: style, color: "white", line: line(run))) }
                run = []
            }
            for q in st.s.indices {
                guard both(q) else { flush(); continue }
                let s = split && solidSplit && st.s[q] >= sEnd - 70 ? "solid" : "dashed"
                if s != style { let p = run.last; flush(); run = p.map { [$0] } ?? []; style = s }
                run.append(st.at(q, rb[li][q]))
            }
            flush()
        }
        let yellowLeft = g.twin(a) != nil || g.roadClass(a) <= 1
        marks.append(LaneMarking(type: "edge", style: "solid", color: yellowLeft ? "yellow" : "white", line: line(st.s.indices.map { st.at($0, lb[0][$0]) })))
        marks.append(LaneMarking(type: "edge", style: "solid", color: "white", line: line(st.s.indices.map { st.at($0, rb[hi - lo][$0]) })))
        if kind == "turn" {
            marks.append(LaneMarking(type: "stop_line", style: "solid", color: "white", line: line([st.at(last, lb[0][last]), st.at(last, rb[hi - lo][last])])))
        }
        // Sign arrows on the tagged stretch (turn:lanes), at set distances before the stop line or split.
        if let lg = lg {
            let tagged = lg.starts_at_m > 0 ? sJ - lg.starts_at_m : sEnd - 100
            for d in [30.0, 100, 200, 350, 500, 750, 950] {
                let s = sEnd - d
                guard s >= max(sStart, tagged - 1) else { continue }
                let q = st.s.indices.min { abs(st.s[$0] - s) < abs(st.s[$1] - s) }!
                for k in 0..<N where k - lo >= 0 && k - lo < lb.count && rb[k - lo][q] - lb[k - lo][q] > W * 0.9 {
                    let ln = lg.lanes[k]
                    arrows.append(LaneArrow(lane: k, indications: ln.indications, active_indication: ln.active_indication, target: P.contains(k),
                                            at: loc.ll(st.at(q, (lb[k - lo][q] + rb[k - lo][q]) / 2)), bearing_deg: st.bearing(q),
                                            distance_before_m: ((sJ - st.s[q]) * 10).rounded() / 10))
                }
            }
        }
        var gore: Gore? = nil, ways = Set(edgeSpans.filter { $0.to > sStart && $0.from < sAfter }.map { g.wayId($0.e) })
        if kind != "turn" {
            let x0 = { (k: Int) in (lb[k - lo][last] + rb[k - lo][last]) / 2 }
            gore = branches(x0: x0, oSet: oSet, lanes: &lanes, marks: &marks, ways: &ways)
        }
        return LaneCorridor(maneuver_index: i, kind: kind, level: level, lane_width_m: W, approach_m: ((sJ - sStart) * 10).rounded() / 10,
                            after_m: ((sAfter - sJ) * 10).rounded() / 10, target_lanes: P, lanes: lanes, markings: marks, gore: gore,
                            arrows: arrows, osm_way_ids: ways.sorted())
    }

    /// The branch not taken: the other way out of the junction closest in direction, followed for `afterM`.
    func otherBranch() -> (first: Int, edges: [Int], turn: Double)? {
        let v = g.target(a)
        func first(_ e: Int) -> Double { let s = g.shape(e); return bearing(s[0], s[1]) }
        let cands = g.outEdges(v).filter { $0 != t && g.target($0) != g.source(a) }.map { ($0, angle(first($0) - m.bearing_before_deg)) }
        guard let o = cands.filter({ abs($0.1) < 60 }).min(by: { abs($0.1) < abs($1.1) }) else { return nil }
        var edges = [o.0], len = g.lengthM(o.0)
        while len < afterM, let cur = edges.last {
            let back = g.source(cur), b = { let s = g.shape(cur); return bearing(s[s.count - 2], s[s.count - 1]) }()
            let next = g.outEdges(g.target(cur)).filter { g.target($0) != back }
            guard let n = next.first(where: { g.wayId($0) == g.wayId(cur) })
                    ?? next.filter({ abs(angle(first($0) - b)) < 35 }).min(by: { abs(angle(first($0) - b)) < abs(angle(first($1) - b)) }) else { break }
            edges.append(n); len += g.lengthM(n)
        }
        return (o.0, edges, o.1)
    }

    /// Approach lanes that feed the other branch (by the LB-029 rules), else every lane that is not a target.
    func otherLanes() -> [Int] {
        let rest = (0..<N).filter { !A.contains($0) }
        guard kind != "turn", let lg = lg, let o = otherBranch() else { return rest }
        let link = { (e: Int) in g.flags(e) & EdgeFlag.link != 0 }
        return laneIndices(lg.lanes.map(\.indications), turn: o.turn, ramp: link(o.first) && !link(a)) ?? rest
    }

    /// Lanes of both branches after the split, the split and gore lines, and the gore between the branches.
    func branches(x0: (Int) -> Double, oSet: [Int], lanes: inout [CorridorLane], marks: inout [LaneMarking], ways: inout Set<UInt64>) -> Gore? {
        let T = Stations(pts, from: sJ, to: sAfter)
        guard T.count >= 2 else { return nil }
        let other = otherBranch()
        var oPts: [P2] = []
        for e in other?.edges ?? [] { ways.insert(g.wayId(e)); oPts += g.shape(e).dropFirst(oPts.isEmpty ? 0 : 1).map(loc.p) }
        let O = oPts.count > 1 ? Stations(oPts, from: 0, to: min(afterM, oPts.indices.dropFirst().reduce(0) { $0 + norm(oPts[$1] - oPts[$1 - 1]) })) : Stations()
        let nT = g.corridorLanes(t) > 0 ? g.corridorLanes(t) : A.count
        let oFeed = oSet.isEmpty ? Array(0..<N) : oSet
        let nO = other.map { g.corridorLanes($0.first) }.flatMap { $0 > 0 ? $0 : nil } ?? oFeed.count
        // Where a branch lane starts: across its feeding approach lanes, spread evenly.
        func start(_ k: Int, _ n: Int, _ feed: [Int]) -> Double {
            let c = feed.sorted().map(x0)
            if n == c.count { return c[k] }
            return c.first! + (n == 1 ? 0.5 : Double(k) / Double(n - 1)) * (c.last! - c.first!)
        }
        // Blend from the approach positions to each branch's own lanes over B, where the branch centrelines have parted
        // by half of both widths.
        let sep = Double(nO + nT) * W / 2
        var B = 80.0
        if O.count > 1, let q = T.s.indices.first(where: { distToPolyline(T.p[$0], O.p) >= sep }) { B = min(max(T.s[q] - sJ, 30), 250) }
        func lanesOn(_ S: Stations, _ d0: Double, _ n: Int, _ feed: [Int], _ e: Int, _ name: String, _ target: Bool) -> (l: [[Double]], r: [[Double]]) {
            let L = leftOffset(e, n)
            var ls: [[Double]] = [], rs: [[Double]] = []
            for k in 0..<n {
                let c = S.s.map { s -> Double in let u = smooth((s - d0) / B); return start(k, n, feed) * (1 - u) + (L + (Double(k) + 0.5) * W) * u }
                ls.append(c.map { $0 - W / 2 }); rs.append(c.map { $0 + W / 2 })
                lanes.append(CorridorLane(branch: name, index: k, target: target, centerline: line(S.s.indices.map { S.at($0, c[$0]) }),
                                          polygon: ring(S.s.indices.map { S.at($0, ls[k][$0]) }, S.s.indices.map { S.at($0, rs[k][$0]) })))
                if k > 0 { marks.append(LaneMarking(type: "lane_line", style: "dashed", color: "white", line: line(S.s.indices.map { S.at($0, ls[k][$0]) }))) }
            }
            return (ls, rs)
        }
        let tb = lanesOn(T, sJ, nT, A, t, "route", true)
        let ob = O.count > 1 ? lanesOn(O, 0, nO, oFeed, other!.first, "other", false) : nil
        // Which side of the other branch the route goes, at the end of the blend.
        var tRight = side >= 0
        if ob != nil {
            let q = T.s.indices.min { abs(T.s[$0] - sJ - B) < abs(T.s[$1] - sJ - B) }!
            let o = O.p.indices.min { norm(O.p[$0] - T.p[q]) < norm(O.p[$1] - T.p[q]) }!
            tRight = ((T.p[q] - O.p[o]) * O.n[o]).sum() > 0
        }
        let tIn = tRight ? tb.l[0] : tb.r[nT - 1], tOut = tRight ? tb.r[nT - 1] : tb.l[0]
        let tInPts = T.s.indices.map { T.at($0, tIn[$0]) }
        marks.append(LaneMarking(type: "edge", style: "solid", color: "white", line: line(T.s.indices.map { T.at($0, tOut[$0]) })))
        guard let ob = ob else {
            marks.append(LaneMarking(type: "edge", style: "solid", color: "white", line: line(tInPts)))
            return nil
        }
        let oIn = tRight ? ob.r[nO - 1] : ob.l[0], oOut = tRight ? ob.l[0] : ob.r[nO - 1]
        let oInPts = O.s.indices.map { O.at($0, oIn[$0]) }
        let yellow = tRight && g.roadClass(other!.first) <= 1
        marks.append(LaneMarking(type: "edge", style: "solid", color: yellow ? "yellow" : "white", line: line(O.s.indices.map { O.at($0, oOut[$0]) })))
        // Gore: from where the facing edges part (> 0.3 m) to where they are 8 m apart (about the physical nose). The gap
        // is signed: negative while the edges overlap (a lane that serves both branches, such as through;slight_right).
        let gap = tInPts.map { q -> Double in
            let o = O.p.indices.min { norm(oInPts[$0] - q) < norm(oInPts[$1] - q) }!
            let away = ((q - oInPts[o]) * O.n[o]).sum() * (tRight ? 1 : -1)
            return away >= 0 ? distToPolyline(q, oInPts) : -distToPolyline(q, oInPts)
        }
        guard let q0 = T.s.indices.first(where: { T.s[$0] - sJ >= B * 0.5 && gap[$0] > 0.3 }) else {
            marks.append(LaneMarking(type: "split_line", style: "solid", color: "white", line: line(tInPts)))
            return nil
        }
        let q1 = T.s.indices.first { $0 > q0 && gap[$0] >= 8 } ?? T.count - 1
        let d0 = T.s[q0] - sJ, d1 = T.s[q1] - sJ
        let o0 = O.s.indices.min { abs(O.s[$0] - d0) < abs(O.s[$1] - d0) }!, o1 = O.s.indices.min { abs(O.s[$0] - d1) < abs(O.s[$1] - d1) }!
        marks.append(LaneMarking(type: "split_line", style: "solid", color: "white", line: line(Array(tInPts[0...q0]))))
        marks.append(LaneMarking(type: "gore_edge", style: "solid", color: "white", line: line(Array(tInPts[q0...q1]))))
        marks.append(LaneMarking(type: "gore_edge", style: "solid", color: "white", line: line(Array(oInPts[min(o0, o1)...o1]))))
        if q1 < T.count - 1 { marks.append(LaneMarking(type: "edge", style: "solid", color: "white", line: line(Array(tInPts[q1...])))) }
        if o1 < O.count - 1 { marks.append(LaneMarking(type: "edge", style: "solid", color: "white", line: line(Array(oInPts[o1...])))) }
        guard q1 > q0, o1 > o0 else { return nil }
        let poly = Array(tInPts[q0...q1]) + Array(oInPts[o0...o1]).reversed()
        return Gore(polygon: (poly + [poly[0]]).map(loc.ll), nose: loc.ll((tInPts[q1] + oInPts[o1]) / 2))
    }
}
