// Map matching v2 (LB-049): an online hidden Markov model over directed road edges.
// States are positions on edges near each fix. A state's score adds
//   emission:   distance from the fix, heading against the edge direction, fix speed against the road's speed;
//   transition: road continuity, i.e. the driving distance on the graph from the previous state, compared with the
//               straight-line distance between the fixes and with speed x time.
// Viterbi runs forward one fix at a time; the answer for a fix is the best state right then (what guidance sees),
// and `recentPath` back-traces the last few fixes.
import Foundation

/// One GPS fix. A negative or nil course or speed means unknown (CoreLocation reports -1).
public struct GPSFix {
    public var lat: Double, lon: Double
    public var course_deg: Double?, speed_mps: Double?
    public var time_s: Double
    public init(lat: Double, lon: Double, course_deg: Double? = nil, speed_mps: Double? = nil, time_s: Double) {
        self.lat = lat; self.lon = lon; self.course_deg = course_deg; self.speed_mps = speed_mps; self.time_s = time_s
    }
}

/// A position on a directed edge of the graph.
public struct RoadMatch: Equatable {
    public var edge: Int
    public var frac: Double                // along the edge, 0 at its source node
    public var lat: Double, lon: Double    // the point on the edge
    public var bearing_deg: Double         // edge direction at that point
    public var distance_m: Double          // from the fix
}

public final class MapMatcher {
    public struct Params {
        public var sigma_m = 10.0          // GPS position noise
        public var radius_m = 60.0         // candidate search radius
        public var candidates = 12         // states per fix, nearest first
        public var headingSigma_deg = 30.0
        public var headingMinSpeed = 3.0   // m/s; below this the course is noise
        public var beta_m = 8.0            // transition scale for |driving distance - expected distance|
        public var uTurnPenalty = 6.0      // log-likelihood cost of reversing onto the twin edge
        public var window = 8              // fixes kept for `recentPath`
        public var maxGap_s = 30.0         // a longer gap (a tunnel, a car park) starts over: bounds the graph search
    }

    public let graph: Graph
    public var params = Params()
    let index: SnapIndex
    /// The vehicle being driven (#162); nil is a car, for which only unconditional bans apply. A vehicle also applies hgv-only
    /// bans (when `hgv`) and drops conditional bans that do not hold at `date` (VehicleFilter). Set it when the profile changes.
    public var vehicle: Vehicle? { didSet { closures = nil } }
    private var closures: (hgv: Bool, inactive: Set<Int>, at: Date)?
    private struct State { var m: RoadMatch; var score: Double; var back: Int }
    private var steps: [[State]] = []  // last `window` fixes, newest last
    private var last: GPSFix?

    /// Builds the engine's snap index if it is not built yet. After that the matcher only reads the graph and its own
    /// copy of the index, so it may live on another thread than the engine (one thread at a time).
    public init(engine: Engine) { graph = engine.graph; index = engine.snapIndex }

    public func reset() { steps = []; last = nil }

    /// Matches one fix; nil when no road is within `radius_m` (the state is kept, so matching resumes after a gap).
    public func update(_ fix: GPSFix) -> RoadMatch? {
        let cands = roads(near: fix.lat, fix.lon, radius_m: params.radius_m).prefix(params.candidates)
        guard !cands.isEmpty else { return nil }
        let emit = cands.map { emission($0, fix) }
        var cur = cands.enumerated().map { State(m: $0.1, score: -.infinity, back: -1) }
        if let prev = steps.last, let p = last, fix.time_s - p.time_s <= params.maxGap_s {
            let dt = max(fix.time_s - p.time_s, 0.5)
            let gc = MapMatcher.meters(p.lat, p.lon, fix.lat, fix.lon)
            let v = [p.speed_mps, fix.speed_mps].compactMap { $0 }.filter { $0 >= 0 }
            let vdt = v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) * dt
            let limit = 2 * gc + (vdt ?? gc) + 100
            let beta = params.beta_m * dt.squareRoot()
            for (i, a) in prev.enumerated() where a.score > -.infinity {
                let reach = distances(from: a.m, limit: limit)
                for (j, b) in cur.enumerated() {
                    guard let r = drive(a.m, b.m, reach) else { continue }
                    var t = -abs(r - gc) / beta
                    if let vdt { t -= abs(r - vdt) / beta }
                    if b.m.edge == graph.twin(a.m.edge) { t -= params.uTurnPenalty }
                    if a.score + t > b.score { cur[j].score = a.score + t; cur[j].back = i }
                }
            }
        }
        if !cur.contains(where: { $0.score > -.infinity }) { for j in cur.indices { cur[j].score = 0; cur[j].back = -1 } }  // a break: start over
        let top = zip(cur.indices, emit).map { cur[$0].score + $1 }.max()!
        for j in cur.indices { cur[j].score += emit[j] - top }
        steps.append(cur)
        if steps.count > params.window { steps.removeFirst() }
        last = fix
        return cur.max { $0.score < $1.score }!.m
    }

    /// Viterbi back-trace over the last `window` fixes, oldest first; ends with what `update` last returned.
    public var recentPath: [RoadMatch] {
        guard var j = steps.last?.indices.max(by: { steps.last![$0].score < steps.last![$1].score }) else { return [] }
        var out: [RoadMatch] = []
        for k in steps.indices.reversed() {
            out.append(steps[k][j].m)
            j = steps[k][j].back
            if j < 0 { break }
        }
        return out.reversed()
    }

    /// The plain nearest road (the matcher's baseline): the nearest edge, its twin when the course points that way.
    public func nearest(_ fix: GPSFix) -> RoadMatch? {
        let near = roads(near: fix.lat, fix.lon, radius_m: params.radius_m)
        guard var best = near.first else { return nil }
        if let c = fix.course_deg, c >= 0, (fix.speed_mps ?? 0) >= params.headingMinSpeed, let tw = graph.twin(best.edge),
           let other = near.first(where: { $0.edge == tw }), MapMatcher.angle(c, other.bearing_deg) < MapMatcher.angle(c, best.bearing_deg) {
            best = other
        }
        return best
    }

    /// Every edge within `radius_m` of the point, projected onto it, nearest first.
    public func roads(near lat: Double, _ lon: Double, radius_m: Double) -> [RoadMatch] {
        let cosLat = cos(lat * .pi / 180), q = xy((lat, lon), cosLat)
        var out: [RoadMatch] = []
        for e in index.near((lat, lon), radius: radius_m) {
            var along = 0.0, best: (d: Double, at: Double, a: LL, b: LL, t: Double)?, from: LL?
            graph.walk(e) { lat, lon in
                defer { from = (lat, lon) }
                guard let p = from else { return }
                let a = xy(p, cosLat), b = xy((lat, lon), cosLat)
                let dx = b.x - a.x, dy = b.y - a.y, len2 = dx * dx + dy * dy
                let t = len2 > 0 ? min(max(((q.x - a.x) * dx + (q.y - a.y) * dy) / len2, 0), 1) : 0
                let d = hypot(q.x - a.x - t * dx, q.y - a.y - t * dy)
                if best == nil || d < best!.d { best = (d, along + t * len2.squareRoot(), p, (lat, lon), t) }
                along += len2.squareRoot()
            }
            guard let h = best, h.d <= radius_m else { continue }
            let (a, b) = (h.a, h.b)
            out.append(RoadMatch(edge: e, frac: along > 0 ? h.at / along : 0, lat: a.lat + h.t * (b.lat - a.lat),
                                 lon: a.lon + h.t * (b.lon - a.lon), bearing_deg: bearing(a, b), distance_m: h.d))
        }
        return out.sorted { ($0.distance_m, $0.edge) < ($1.distance_m, $1.edge) }
    }

    private func emission(_ m: RoadMatch, _ fix: GPSFix) -> Double {
        var l = -0.5 * pow(m.distance_m / params.sigma_m, 2)
        if let c = fix.course_deg, c >= 0, let v = fix.speed_mps, v >= params.headingMinSpeed {
            l -= 0.5 * pow(MapMatcher.angle(c, m.bearing_deg) / params.headingSigma_deg, 2)
        }
        let road = graph.speedKmh(m.edge) / 3.6  // much faster than the road allows: probably another road
        if let v = fix.speed_mps, road > 0 { l -= max(v - 1.3 * road - 5, 0) / 3 }
        return l
    }

    /// Driving distance from a to b: along a's edge, or through the graph (`reach`) and into b's edge.
    private func drive(_ a: RoadMatch, _ b: RoadMatch, _ reach: [Int: Double]) -> Double? {
        if a.edge == b.edge {
            let d = (b.frac - a.frac) * graph.lengthM(a.edge)
            if d > -2 * params.sigma_m { return abs(d) }  // a short step back is noise
        }
        guard let end = reach[b.edge] else { return nil }
        return end - (1 - b.frac) * graph.lengthM(b.edge)
    }

    /// Bounded Dijkstra over edges (#108): `[edge: driven distance from a to the end of that edge]`. A turn that a
    /// restriction bans is not taken, so a transition never uses one. Via-way bans are checked along the best path
    /// found to each edge (an approximation); edges before a's edge are unknown, so a ban that needs them is not
    /// applied. Without a `vehicle` (a car) hgv-only bans do not apply and no conditional
    /// restriction is switched off; with one, hgv-only bans apply to an hgv and conditional bans follow the clock (#162). Leaving a's edge by its twin is not offered: a U-turn is scored apart.
    private func distances(from a: RoadMatch, limit: Double) -> [Int: Double] {
        let (hgv, inactive) = turnRules()
        let e0 = a.edge, twin0 = graph.twin(e0)
        var dist: [Int: Double] = [:], parent: [Int: Int] = [:], done = Set<Int>()
        var open = [(e0, (1 - a.frac) * graph.lengthM(e0))]
        while let k = open.indices.min(by: { open[$0].1 < open[$1].1 }) {
            let (e, de) = open.remove(at: k)
            guard done.insert(e).inserted, de - graph.lengthM(e) <= limit else { continue }
            for f in graph.outEdges(graph.target(e)) where f != e0 && !(e == e0 && f == twin0) {
                let df = de + graph.lengthM(f)
                guard df < dist[f] ?? .infinity else { continue }
                let banned = graph.bansTurn(e, f, hgv: hgv, inactive: inactive) { n in  // the n-th edge driven before e
                    var c = e
                    for _ in 1..<n { guard let p = parent[c] else { return nil }; c = p }
                    return parent[c]
                }
                if banned { continue }
                dist[f] = df; parent[f] = e; open.append((f, df))
            }
        }
        return dist
    }

    /// hgv flag and inactive restrictions for `vehicle`; conditional windows are re-evaluated every 15 minutes.
    private func turnRules() -> (Bool, Set<Int>) {
        guard let v = vehicle else { return (false, []) }
        if let c = closures, Date().timeIntervalSince(c.at) < 900 { return (c.hgv, c.inactive) }
        let vf = VehicleFilter(graph, v, at: Date())
        closures = (vf.hgv, vf.inactiveRestrictions(), Date())
        return (closures!.hgv, closures!.inactive)
    }

    public static func angle(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    public static func meters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double { dist((lat1, lon1), (lat2, lon2)) }
}

extension Engine {
    /// A matcher on this engine's graph (LB-049); see `MapMatcher`.
    public func makeMatcher() -> MapMatcher { MapMatcher(engine: self) }
}

extension Graph {
    /// Speed behind `weight_ms`, m/s x 3.6 (graph.md EDGES offset 29).
    func speedKmh(_ e: Int) -> Double { Double(ld(rec(4, e, 32, 29), UInt8.self)) }
}

extension SnapIndex {
    /// Edges in the cells that a circle of `radius` metres around p touches, each once.
    func near(_ p: LL, radius: Double) -> [Int] {
        let dLat = radius / 110_574, dLon = radius / (111_320 * cos(p.lat * .pi / 180))
        let r0 = max(Int((p.lat - dLat - minLat) / Self.cell), 0), r1 = min(Int((p.lat + dLat - minLat) / Self.cell), rows - 1)
        let c0 = max(Int((p.lon - dLon - minLon) / Self.cell), 0), c1 = min(Int((p.lon + dLon - minLon) / Self.cell), cols - 1)
        guard r0 <= r1, c0 <= c1 else { return [] }
        var all: [Int] = []
        for r in r0...r1 { for c in c0...c1 { let k = r * cols + c; for i in Int(first[k])..<Int(first[k + 1]) { all.append(Int(items[i])) } } }
        if r0 == r1 && c0 == c1 { return all }  // one cell lists an edge once
        all.sort()
        var n = 0
        for e in all where n == 0 || all[n - 1] != e { all[n] = e; n += 1 }
        all.removeLast(all.count - n)
        return all
    }
}
