// Horizon profiles (LB-045, docs/interfaces/horizon.md "Profiles"): per-edge spots from the graph attributes, added by
// `Horizon.grow` as it adds each edge to a path, so the main path, sub-paths and `extend` all get them from one place.
import Foundation
import LowbridgeEngine

/// Spots collected while growing a path (all offsets in the path's own metres).
struct Spots {
    var road: [RoadSpot] = [], speed: [SpeedSpot] = [], lanes: [LanesSpot] = [], laneChange: [LaneChangeSpot] = []
    var curvature: [CurvatureSpot] = [], gradient: [GradientSpot] = [], curve: [CurveSpot] = []
    var feature: [FeatureSpot] = [], restriction: [RestrictionSpot] = []

    /// The profiles of a whole path (`full`, with `kind`) or of an `extend` (kind nil). `curve` is known only up to the start of
    /// a curve still open at the end, so its `to_m` stays behind `to_m` until the curve closes.
    func profiles(_ g: Horizon.Grown, full: Bool) -> HorizonProfiles {
        func p<S>(_ kind: String, _ spots: [S], to: Double? = nil) -> Profile<S> { Profile(kind: full ? kind : nil, to_m: to ?? Double(g.dm) / 10, spots: spots) }
        return HorizonProfiles(speed_limit: p("step", speed), road: p("step", road), lanes: p("step", lanes), lane_change: p("spot", laneChange),
                               curvature: p("linear", curvature), gradient: p("linear", gradient), curve: p("spot", curve, to: g.curveTo),
                               road_feature: p("spot", feature), restriction: p("spot", restriction))
    }
}

/// A run of curvature samples of one sign and radius <= `maxRadius_m`, still open at the end of what has been grown.
struct CurveRun { var start: Int, sign: Double, apexK: Double, apexDm: Int, last: Int }

extension Horizon {
    static let maxRadius_m = 300.0, maxGap_m = 60.0, minLength_m = 20.0

    /// (Re)build the per-quarter-hour attribute reader (conditional speed limits are evaluated at the fix time).
    func setTime(_ t: Date) {
        let b = Int(t.timeIntervalSince1970 / 900)
        if attrs == nil || b != attrsBucket { attrs = EdgeAttributes(graph, vehicle: vehicle, at: t); attrsBucket = b }
    }

    func speedSpot(_ e: Int, at dm: Int) -> SpeedSpot {
        guard let l = attrs!.speedLimit(e) else { return SpeedSpot(at_m: m(dm)) }
        return SpeedSpot(at_m: m(dm), value: l.value, unit: l.unit, limit_mps: ((Double(l.value) * (l.unit == "mph" ? 0.44704 : 1 / 3.6)) * 10).rounded() / 10,
                         source: l.source, conditions: l.conditions)
    }

    /// Add edge e (starting at `cur.dm`) to the profiles.
    func profiles(_ e: Int, _ cur: inout Cursor, _ sp: inout Spots) {
        let g = graph, at = cur.dm, len = lenDm(e), prev = cur.tail.last, a = attrs!
        // speed_limit: one spot per change; a stretch with conditions always has its own spot, so `update` can replace it.
        let s = speedSpot(e, at: at)
        if let l = cur.speed, l.conditions.isEmpty, s.conditions.isEmpty, same(l, s) {} else { sp.speed.append(s) }
        cur.speed = s
        // lanes and lane_change (only along the same road: the same way or name)
        let n = g.laneCount(e)
        if !cur.started || n != cur.lanes { sp.lanes.append(LanesSpot(at_m: m(at), count: n)) }
        if let p = prev, let from = cur.lanes ?? g.laneCount(p), let to = n, from != to, g.wayId(p) == g.wayId(e) || (!g.label(e).name.isEmpty && g.label(e).name == g.label(p).name) {
            sp.laneChange.append(LaneChangeSpot(at_m: m(at), change: to > from ? "added" : "ends", side: nil, from: from, to: to))
        }
        cur.lanes = n
        // curvature (shape points only) and the curve spots derived from it
        if !cur.started && !g.hasCurvature { sp.curvature.append(CurvatureSpot(at_m: m(at), curvature_1pm: nil)) }
        if !cur.started && !g.hasElevation { sp.gradient.append(GradientSpot(at_m: m(at), gradient_pct: nil)) }
        if g.hasCurvature {
            let k = g.curvature(e)
            if k.isEmpty { addCurvature(at + len / 2, 0, &sp) }  // a straight piece between nodes: one 0 spot in the middle
            else {
                let pts = g.shape(e)
                var cum = [0.0]
                for i in 1..<pts.count { cum.append(cum[i - 1] + metres(pts[i - 1], pts[i])) }
                for (i, x) in k.enumerated() {
                    let d = at + Int((cum[i + 1] / max(cum.last!, 1e-9) * Double(len)).rounded())
                    addCurvature(d, x, &sp); curveSample(d, x, &cur, &sp)
                }
            }
        }
        if let r = cur.run, at + len - r.last > dmOf(Self.maxGap_m) { closeCurve(&cur, &sp) }
        // gradient: one spot at the middle of each 50 m step
        if let gr = g.gradient(e) {
            for (j, x) in gr.enumerated() {
                let lo = j * 500, hi = min(lo + 500, len)
                sp.gradient.append(GradientSpot(at_m: m(at + (lo + hi) / 2), gradient_pct: x))
            }
        }
        // road features, then vehicle limits (merged over consecutive edges within this growth)
        for f in a.features(e) {
            let off = Int((f.frac * Double(len)).rounded())
            let pt = point(e, f.frac * g.lengthM(e))
            sp.feature.append(FeatureSpot(at_m: m(at + off), length_m: 0, type: f.type, applies_to: f.applies_to, detail: f.detail,
                                          location: HorizonCoordinate(lat: (pt.0 * 1e6).rounded() / 1e6, lon: (pt.1 * 1e6).rounded() / 1e6), osm_way_id: g.wayId(e)))
        }
        for l in a.limits(e) {
            if let i = sp.restriction.lastIndex(where: { $0.type == l.type }), sp.restriction[i].value == l.value, sp.restriction[i].blocks_vehicle == l.blocks,
               dmOf(sp.restriction[i].span_end) == at {
                sp.restriction[i].length_m = m(at + len) - sp.restriction[i].at_m
            } else {
                sp.restriction.append(RestrictionSpot(at_m: m(at), length_m: m(len), type: l.type, value: l.value, unit: l.unit, blocks_vehicle: l.blocks, osm_way_id: g.wayId(e)))
            }
        }
        cur.started = true
    }

    /// A curvature spot; a third 0 in a row replaces the middle one.
    func addCurvature(_ dm: Int, _ k: Double, _ sp: inout Spots) {
        let v = (k * 1e5).rounded() / 1e5, n = sp.curvature.count
        if v == 0, n >= 2, sp.curvature[n - 1].curvature_1pm == 0, sp.curvature[n - 2].curvature_1pm == 0 { sp.curvature.removeLast() }
        sp.curvature.append(CurvatureSpot(at_m: m(dm), curvature_1pm: v))
    }

    /// Curve detection: consecutive samples of one sign, each with radius <= 400 m and at most 60 m apart.
    func curveSample(_ dm: Int, _ k: Double, _ cur: inout Cursor, _ sp: inout Spots) {
        let strong = abs(k) >= 1 / Self.maxRadius_m, sign: Double = k > 0 ? 1 : -1
        if var r = cur.run {
            if strong && sign == r.sign && dm - r.last <= dmOf(Self.maxGap_m) {
                r.last = dm
                if abs(k) > r.apexK { r.apexK = abs(k); r.apexDm = dm }
                cur.run = r; return
            }
            closeCurve(&cur, &sp)
        }
        if strong { cur.run = CurveRun(start: dm, sign: sign, apexK: abs(k), apexDm: dm, last: dm) }
    }

    /// End the open curve; it becomes a spot if it is at least 20 m long.
    func closeCurve(_ cur: inout Cursor, _ sp: inout Spots) {
        guard let r = cur.run else { return }
        cur.run = nil
        guard r.last - r.start >= dmOf(Self.minLength_m) else { return }
        let radius = 1 / r.apexK
        sp.curve.append(CurveSpot(at_m: m(r.start), length_m: m(r.last - r.start), direction: r.sign > 0 ? "right" : "left", radius_m: (radius * 10).rounded() / 10,
                                  apex_at_m: m(r.apexDm), advisory_mps: ((Self.curveLateralAccel_mps2 * radius).squareRoot() * 10).rounded() / 10))
    }

    /// Junction control facing the approach edge a (graph.md FEATURES at the end of a, else the node's signal flag).
    func control(_ a: Int, _ v: Int) -> String? {
        let types = graph.hasFeatures ? attrs!.features(a).filter { $0.frac >= 1 - 1e-6 }.map(\.type) : []
        if types.contains("traffic_signals") || graph.nodeFlags(v) & 1 != 0 { return "traffic_signals" }
        return ["stop", "give_way"].first { types.contains($0) } ?? (graph.hasFeatures ? "none" : nil)
    }

    /// Path offset where the tagged way of the approach edge (the cursor's last edge) starts, at least the path's `start_m`.
    func wayStart(_ cur: Cursor, _ id: UInt32) -> Double {
        let way = graph.wayId(cur.tail.last!)
        var start = cur.dm
        for e in cur.tail.reversed() { if graph.wayId(e) != way { break }; start -= lenDm(e) }
        return m(max(start, dmOf(store.paths[id]?.start_m ?? 0)))
    }

    /// A conditional speed limit starts or ends (the clock moved on): `update` the main path's spots whose value changed.
    func conditionsChanged(_ main: UInt32, _ time: Date) {
        guard let p = store.paths[main], let sp = p.profiles.speed_limit else { return }
        for old in sp.spots where !old.conditions.isEmpty {
            guard let e = p.edges.first(where: { dmOf($0.start_m) == dmOf(old.at_m) }) else { continue }
            let new = speedSpot(e.edge, at: dmOf(old.at_m))
            if new != old {
                send(.update(HorizonUpdate(path_id: main, profile: "speed_limit", from_m: old.at_m, to_m: m(dmOf(old.at_m) + lenDm(e.edge)), spots: [new])))
            }
        }
    }

    func same(_ a: SpeedSpot, _ b: SpeedSpot) -> Bool { var x = a; x.at_m = b.at_m; return x == b }
}
