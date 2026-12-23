// NAV-2 measurement: alternatives, synthetic live traffic and a closure on a trip planned from cells.
//   lowbridge-cells nav2 <cells dir> <out.json> <lat,lon,lat,lon>... [--config auto,end4,pop30]
// Per trip: the cell route, the alternatives on the loaded roads, a made-up jam and a made-up closure on the route (synthetic flow tiles
// through the real decoder and matcher), the route under each, and what a traffic reroute would save. No TomTom data.
import Foundation
import LowbridgeEngine

func nav2(cells: String, out: String, trips: [String], config: CorridorConfig) throws {
    func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
    var rows: [[String: Any]] = []
    for t in trips where t.contains(",") && !t.hasPrefix("--") {
        let p = t.split(separator: ",").compactMap { Double($0) }
        guard p.count == 4 else { continue }
        var row: [String: Any] = ["trip": t]
        try autoreleasepool {
            let r = CellRouter(store: try CellStore(root: URL(fileURLWithPath: cells)), config: config)
            r.skeleton = try skeleton()
            var req = RouteRequest(origin: Coordinate(lat: p[0], lon: p[1]), destination: Coordinate(lat: p[2], lon: p[3]))
            req.departure_time = "2026-12-16T15:00:00Z"; req.options = RouteOptions(); req.options?.lane_corridors = true
            var t0 = now()
            let (resp, st) = try r.route(req)
            guard var route = resp.route, var eng = r.lastEngine else { row["error"] = resp.error?.code ?? "?"; return }
            row["route_s"] = now() - t0; row["km"] = route.distance_m / 1000; row["typical_min"] = route.duration_s / 60
            row["cells_local"] = st.localCells; row["cells_hw"] = st.hwCells; row["fetched_mb"] = Double(st.fetchedBytes) / 1e6
            var a = req; a.options?.alternatives = 3
            t0 = now()
            if let (ar, e2, st2) = try r.routeWithAlternatives(a) {
                let rs = ar.routes ?? [ar.route!]
                row["alt_s"] = now() - t0; row["alts"] = rs.count - 1
                row["alt_extra_min"] = rs.dropFirst().map { ($0.duration_s - rs[0].duration_s) / 60 }
                row["alt_km"] = rs.dropFirst().map { $0.distance_m / 1000 }
                row["alt_share_of_best_pct"] = rs.dropFirst().map { alt in
                    let best = Set(rs[0].edge_ids ?? []); let g = e2.graph
                    let shared = (alt.edge_ids ?? []).filter { best.contains($0) }.reduce(0.0) { $0 + g.lengthM($1) }
                    return (shared / max((alt.edge_ids ?? []).reduce(0.0) { $0 + g.lengthM($1) }, 1) * 100).rounded() }
                row["wide_best_min"] = rs[0].duration_s / 60; row["wide_nodes"] = st2.nodes; row["wide_edges"] = st2.edges
                row["wide_mid_cells"] = st2.hwCells; row["wide_join_s"] = st2.joinSeconds; row["wide_fetched_mb_extra"] = Double(st2.fetchedBytes) / 1e6
                // rule sweep on the wide graph (Engine.alternativeRules): how many alternatives, and how much slower each is
                var sweep: [[String: Any]] = []
                let saved = Engine.alternativeRules
                let variants: [(String, (inout AlternativeRules) -> Void)] = [
                    ("default", { _ in }), ("long1.6", { $0.longLocalStretch = 1.6 }), ("long2.0", { $0.longLocalStretch = 2.0 }),
                    ("long1.6+share.85", { $0.longLocalStretch = 1.6; $0.maxShare = 0.85 }), ("long2.0+pen2", { $0.longLocalStretch = 2.0; $0.penalty = 2.0 }),
                    ("long2.0+pen2+stretch1.5", { $0.longLocalStretch = 2.0; $0.penalty = 2.0; $0.maxStretch = 1.5 })]
                for (name, f) in variants {
                    var rules = saved; f(&rules); Engine.alternativeRules = rules
                    let t1 = now()
                    if let (vr, _, _) = try r.routeLoaded(a) {
                        let vs = vr.routes ?? [vr.route!]
                        sweep.append(["rules": name, "alts": vs.count - 1, "extra_min": vs.dropFirst().map { ($0.duration_s - vs[0].duration_s) / 60 }, "s": now() - t1])
                    }
                }
                Engine.alternativeRules = saved
                row["rule_sweep"] = sweep
                r.commitWide(e2); route = rs[0]; eng = e2
            } else { row["alts"] = -1 }
            let km = route.distance_m
            let jamFrom = km / 3, jamTo = min(km / 3 + 15_000, km * 0.9)
            func overlay(_ pieces: [SyntheticFlow.Piece]) -> TrafficOverlay {
                var ids = Set<TileID>()
                for pc in pieces { for q in pc.pts { ids.insert(.containing(lat: q.lat, lon: q.lon, z: 12)) } }
                let tiles = ids.sorted().map { ($0, SyntheticFlow.tile($0, SyntheticFlow.touching($0, pieces))) }
                return eng.trafficOverlay(tiles: tiles, age_s: 0, observed_at: nil, source: "synthetic").0
            }
            let jam = SyntheticFlow.stretch(of: route, fromM: jamFrom, toM: jamTo, rel: 0.3, id: "jam")
            t0 = now(); let jo = overlay(jam); row["match_s"] = now() - t0; row["jam_edges"] = jo.edges.count
            var tr = req; tr.traffic = jo; tr.options?.alternatives = 3
            t0 = now()
            if let (jr, _, dropped) = try r.routeLoaded(tr), let b = jr.route {
                let rs = jr.routes ?? [b]
                row["jam_s"] = now() - t0
                row["jam_best_min"] = b.duration_s / 60; row["jam_delay_min"] = (b.traffic?.delay_s ?? 0) / 60
                row["jam_route_changed"] = b.edge_ids != route.edge_ids
                row["jam_alts"] = rs.count - 1; row["jam_alts_dropped"] = dropped
                row["jam_alt_min"] = rs.dropFirst().map { $0.duration_s / 60 }
                var same = req; same.traffic = jo
                if let old = eng.remaining(of: route, from: 0, request: same) {
                    row["old_route_under_jam_min"] = old.duration_s / 60; row["saving_min"] = (old.duration_s - b.duration_s) / 60
                }
            } else { row["jam_alts"] = -1 }
            let cl = SyntheticFlow.stretch(of: route, fromM: km * 0.66, toM: km * 0.66 + 1500, rel: 0.05, closed: true, id: "closed")
            let co = overlay(cl); row["closed_edges"] = co.closed?.count ?? 0
            var cr = req; cr.traffic = co
            t0 = now()
            if let (rr, _, _) = try r.routeLoaded(cr), let b = rr.route {
                row["closure_s"] = now() - t0; row["closure_route_min"] = b.duration_s / 60
                row["closure_avoided"] = (b.traffic?.closed_edges ?? 0) == 0
                if let old = eng.remaining(of: route, from: 0, request: cr) { row["old_under_closure_closed_ahead"] = old.closedAhead }
            } else { row["closure_route"] = "needs cells outside the loaded ones" }
        }
        rows.append(row)
        print(String(decoding: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self)); fflush(stdout)
    }
    try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys, .prettyPrinted]).write(to: URL(fileURLWithPath: out))
}
