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
        var out: [TollSegment] = [], bridge = 0.0, tunnel = 0.0, driven = 0.0
        var open = false, key = ""
        func C(_ p: LL) -> Coordinate { Coordinate(lat: (p.lat * 1e6).rounded() / 1e6, lon: (p.lon * 1e6).rounded() / 1e6) }
        func close() {
            guard open, !out.isEmpty else { return }
            out[out.count - 1].kind = bridge * 2 > out[out.count - 1].length_m ? "bridge" : tunnel * 2 > out[out.count - 1].length_m ? "tunnel" : "road"
            open = false; bridge = 0; tunnel = 0
        }
        for p in pieces {
            let len = g.lengthM(p.e) * p.part
            defer { driven += len }
            guard g.flags(p.e) & EdgeFlag.toll != 0, p.part > 0, let first = p.pts.first, let last = p.pts.last else { close(); continue }
            let l = g.label(p.e), name = l.name.isEmpty ? l.ref : l.name, k = name.isEmpty ? "way \(g.wayId(p.e))" : name
            if open && k == key {
                out[out.count - 1].length_m += len; out[out.count - 1].end_location = C(last)
            } else {
                close()
                out.append(TollSegment(name: name.isEmpty ? "toll road" : name, ref: l.ref, kind: "road", from_m: driven, length_m: len,
                                       location: C(first), end_location: C(last), osm_way_id: g.wayId(p.e)))
                open = true; key = k
            }
            if g.flags(p.e) & (1 << 6) != 0 { bridge += len }
            if g.flags(p.e) & (1 << 5) != 0 { tunnel += len }
        }
        close()
        for i in out.indices { out[i].from_m = (out[i].from_m * 10).rounded() / 10; out[i].length_m = (out[i].length_m * 10).rounded() / 10 }
        return RouteTolls(has_toll: !out.isEmpty, length_m: (out.reduce(0) { $0 + $1.length_m } * 10).rounded() / 10, segments: out)
    }
}
