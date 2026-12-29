// Multiple stops (LB-051): origin -> waypoints in order -> destination, routed leg by leg with the ordinary search.
import Foundation

extension Engine {
    static let maxWaypoints = 20

    /// Each leg is a normal request, so it honours the vehicle and options; only the first uses the start heading.
    /// Leg n departs at departure_time + the reported duration_s of legs 1..n-1 (no departure_time: now, read once), so conditional
    /// restrictions, conditional speed limits and the learned time band are evaluated when the vehicle gets there (LB-103).
    /// The learned trip constant is added once, to leg 1 (LB-104), so the legs still add up to the route's duration.
    /// A leg starts where the previous one ended (its snapped point, so nothing is snapped twice). A failing leg reports its error with "leg N: ".
    func computeVia(_ req: RouteRequest, _ waypoints: [Coordinate], _ ctx: RequestContext) throws -> Route {
        guard waypoints.count <= Self.maxWaypoints else { throw RouteError(code: "invalid_request", message: "more than \(Self.maxWaypoints) waypoints") }
        if waypoints.contains(where: { ($0.number ?? 1) < 1 }) { throw RouteError(code: "invalid_request", message: "waypoint number must be at least 1") }
        let points = [req.origin] + waypoints + [req.destination]
        var legs: [Route] = [], from = req.origin, starts: [Coordinate] = []
        let learned = req.options?.cost_model == "learned" ? model : nil
        let depart: Date? = req.departure_time == nil ? Date() : req.departure_time.flatMap { ISO8601DateFormatter().date(from: $0) }  // nil: bad departure_time, leg 1 reports it
        var offset = 0.0
        for (i, to) in points.dropFirst().enumerated() {
            var r = req
            r.waypoints = nil
            r.options?.alternatives = nil  // no alternatives for trips with stops (LB-050)
            r.origin = from; starts.append(from)
            r.destination = Coordinate(lat: to.lat, lon: to.lon)
            if i > 0 { r.start_heading_deg = nil }
            do { legs.append(try compute(r, ctx, at: depart.map { $0.addingTimeInterval(offset) }, addTripConstant: false, moveOrigin: i == 0).route) } catch var e as RouteError { e.message = "leg \(i + 1): " + e.message; throw e }
            if i == 0, let m = learned { legs[0].duration_s = ((legs[0].duration_s + m.costs(departure: depart).tripConstantS) * 1000).rounded() / 1000 }
            offset += legs[i].duration_s
            let s = legs[i].snapped_destination
            from = Coordinate(lat: s.lat, lon: s.lon)
        }
        var out = Self.join(legs, stops: waypoints)
        for i in starts.indices { out.legs![i].from = starts[i] }
        return out
    }

    static func join(_ legs: [Route], stops: [Coordinate]) -> Route {
        var out = legs[0]
        out.maneuvers = []; out.warnings = []; out.speed_limits = nil; out.road_features = nil; out.lane_moments = []; out.lane_traps = legs.allSatisfy { $0.lane_traps != nil } ? [] : nil; out.hard_turns = legs.allSatisfy { $0.hard_turns != nil } ? [] : nil; out.tradeoff = nil; out.curb = legs.contains { $0.curb != nil } ? CurbArrival(extra_s: legs.reduce(0) { $0 + ($1.curb?.extra_s ?? 0) }) : nil; out.edge_ids = legs.allSatisfy { $0.edge_ids != nil } ? [] : nil
        out.lane_corridors = legs[0].lane_corridors == nil ? nil : []  // LB-066: per leg, re-indexed below
        out.tolls = legs.allSatisfy { $0.tolls != nil } ? RouteTolls(has_toll: false, length_m: 0, segments: []) : nil  // NAV-12: legs' stretches, offset below
        var before = 0.0  // metres driven before this leg: limits and features are measured from the route start
        var coords: [[Double]] = [], summary: [RouteLeg] = []
        for (i, l) in legs.enumerated() {
            let shift = max(coords.count - 1, 0)  // a leg's first point is the previous leg's last
            coords += i == 0 ? l.geometry.coordinates : Array(l.geometry.coordinates.dropFirst())
            var ms = l.maneuvers
            for k in ms.indices { ms[k].geometry_index += shift }
            if i < legs.count - 1 {
                ms[ms.count - 1].type = "arrive_waypoint"
                let number = stops[i].number ?? i + 1, label = stops[i].name
                ms[ms.count - 1].instruction = "Stop \(number) ahead" + (label.map { $0.isEmpty ? "" : ": " + $0 } ?? "")
                ms[ms.count - 1].waypoint_index = i; ms[ms.count - 1].waypoint_number = number; ms[ms.count - 1].waypoint_label = label
            }
            var leg = RouteLeg(distance_m: l.distance_m, duration_s: l.duration_s, arrive_maneuver_index: out.maneuvers.count + ms.count - 1)
            if i < legs.count - 1 { leg.waypoint_index = i; leg.waypoint_number = stops[i].number ?? i + 1; leg.waypoint_label = stops[i].name }
            summary.append(leg)
            out.warnings += l.warnings.filter { w in !(w.code == "cost_model_fallback" && out.warnings.contains { $0.code == w.code }) }
                .map { var w = $0; w.maneuver_index = w.maneuver_index.map { $0 + out.maneuvers.count }; return w }
            out.lane_moments! += (l.lane_moments ?? []).map { var x = $0; x.maneuver_index += out.maneuvers.count; return x }
            if let lt = l.lane_traps, out.lane_traps != nil { out.lane_traps! += lt.map { var x = $0; x.distance_m += before; x.geometry_index += shift; return x } }
            if let lc = l.lane_corridors { out.lane_corridors = (out.lane_corridors ?? []) + lc.map { var x = $0; x.maneuver_index += out.maneuvers.count; return x } }
            if let h = l.hard_turns, out.hard_turns != nil { out.hard_turns! += h.map { var x = $0; x.geometry_index += shift; x.maneuver_index = x.maneuver_index.map { $0 + out.maneuvers.count }; return x } }
            out.maneuvers += ms
            if let sl = l.speed_limits { out.speed_limits = (out.speed_limits ?? []) + sl.map { var x = $0; x.from_m += before; x.to_m += before; return x } }
            if let rf = l.road_features { out.road_features = (out.road_features ?? []) + rf.map { var x = $0; x.distance_m += before; return x } }
            if let t = l.tolls, out.tolls != nil { out.tolls!.segments += t.segments.map { var x = $0; x.from_m += before; return x } }
            if let ids = l.edge_ids, let had = out.edge_ids { let k = had.count - (ids.first == had.last && !had.isEmpty ? 1 : 0); summary[i].edges = k..<(k + ids.count) }
            if let ids = l.edge_ids, out.edge_ids != nil { out.edge_ids! += ids.first == out.edge_ids!.last ? Array(ids.dropFirst()) : ids }  // a leg starts on the edge the last one ended on
            before += l.distance_m
        }
        out.distance_m = (summary.reduce(0) { $0 + $1.distance_m } * 10).rounded() / 10
        out.duration_s = (summary.reduce(0) { $0 + $1.duration_s } * 1000).rounded() / 1000
        out.geometry = LineString(coordinates: coords)
        out.snapped_destination = legs[legs.count - 1].snapped_destination
        out.legs = summary
        if let t = out.tolls { out.tolls = RouteTolls(has_toll: !t.segments.isEmpty, length_m: t.segments.reduce(0) { $0 + $1.length_m }, segments: t.segments) }
        return out
    }
}
