// Where a route pays tolls (route.md 1.13, NAV-12): the stretches of toll-flagged edges (graph flag bit 3, OSM `toll=yes`), joined by
// road, with where they start and how long they are. Prices are not in the graph; the app turns these stretches into an estimate range.
import Foundation

public struct TollSegment: Codable {
    public var name: String          // road name, else ref, else "toll road"
    public var ref: String           // route number, "" if none
    public var kind: String          // "road", or "bridge" / "tunnel" when most of the stretch is one (flat-fee crossings)
    public var from_m: Double        // metres from the route start to where the toll stretch starts
    public var length_m: Double      // metres of route on it
    public var location: Coordinate  // where it starts
    public var end_location: Coordinate
    public var osm_way_id: UInt64    // first way of the stretch
}

/// `tolls` is `[]` when the route is toll-free; the whole field is absent only on engines older than 1.13.
public struct RouteTolls: Codable {
    public var has_toll: Bool
    public var length_m: Double
    public var segments: [TollSegment]
}

extension Engine {
    /// `pieces`: the route's edges with the part of each that is driven, as `build` has them.
    func tollInfo(_ pieces: [(e: Int, pts: [LL], part: Double)]) -> RouteTolls {
        let g = graph
        // A run is toll edges with less than `joinGapM` of other road between them (a ramp or a plaza approach is one toll road);
        // it is named after the named road with most toll length in it.
        let joinGapM = 400.0
        struct Run { var from = 0.0, to = 0.0, bridge = 0.0, tunnel = 0.0, len = 0.0; var first: LL, last: LL; var way: UInt64; var names: [String: Double] = [:], refs: [String: Double] = [:] }
        var runs: [Run] = [], driven = 0.0
        func C(_ p: LL) -> Coordinate { Coordinate(lat: (p.lat * 1e6).rounded() / 1e6, lon: (p.lon * 1e6).rounded() / 1e6) }
        for p in pieces {
            let len = g.lengthM(p.e) * p.part
            defer { driven += len }
            guard g.flags(p.e) & EdgeFlag.toll != 0, p.part > 0, let first = p.pts.first, let last = p.pts.last else { continue }
            let l = g.label(p.e)
            if var r = runs.last, driven - r.to < joinGapM {
                r.to = driven + len; r.len += len; r.last = last
                runs[runs.count - 1] = r
            } else {
                runs.append(Run(from: driven, to: driven + len, len: len, first: first, last: last, way: g.wayId(p.e)))
            }
            let i = runs.count - 1
            if !l.name.isEmpty { runs[i].names[l.name, default: 0] += len }
            if !l.ref.isEmpty { runs[i].refs[l.ref, default: 0] += len }
            if g.flags(p.e) & (1 << 6) != 0 { runs[i].bridge += len }
            if g.flags(p.e) & (1 << 5) != 0 { runs[i].tunnel += len }
        }
        var out = runs.map { r -> TollSegment in
            let name = r.names.max { $0.value < $1.value }?.key, ref = r.refs.max { $0.value < $1.value }?.key ?? ""
            let span = r.to - r.from
            return TollSegment(name: name ?? (ref.isEmpty ? "toll road" : ref), ref: ref,
                               kind: r.bridge * 2 > r.len ? "bridge" : r.tunnel * 2 > r.len ? "tunnel" : "road",
                               from_m: r.from, length_m: min(r.len, span), location: C(r.first), end_location: C(r.last), osm_way_id: r.way)
        }
        for i in out.indices { out[i].from_m = (out[i].from_m * 10).rounded() / 10; out[i].length_m = (out[i].length_m * 10).rounded() / 10 }
        return RouteTolls(has_toll: !out.isEmpty, length_m: (out.reduce(0) { $0 + $1.length_m } * 10).rounded() / 10, segments: out)
    }
}
