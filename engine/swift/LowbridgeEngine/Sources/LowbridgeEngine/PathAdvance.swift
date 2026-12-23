// Dead reckoning on the road graph (NAV-17, US-24): where a car that was on `m` is after driving `meters` more, when no fix says. It
// follows the road: at a junction the way that bends least (a car in a tunnel or an urban canyon is mostly going straight on).
import Foundation

extension MapMatcher {
    /// The point `frac` along `edge`, with the direction of travel there.
    public func locate(edge: Int, frac: Double) -> RoadMatch {
        let pts = graph.shape(edge)
        guard pts.count >= 2 else { return RoadMatch(edge: edge, frac: frac, lat: pts.first?.lat ?? 0, lon: pts.first?.lon ?? 0, bearing_deg: 0, distance_m: 0) }
        var total = 0.0
        for k in 1..<pts.count { total += MapMatcher.meters(pts[k - 1].lat, pts[k - 1].lon, pts[k].lat, pts[k].lon) }
        var want = min(max(frac, 0), 1) * total, k = 1
        while k < pts.count - 1 {
            let l = MapMatcher.meters(pts[k - 1].lat, pts[k - 1].lon, pts[k].lat, pts[k].lon)
            if want <= l { break }
            want -= l; k += 1
        }
        let a = pts[k - 1], b = pts[k], l = MapMatcher.meters(a.lat, a.lon, b.lat, b.lon), t = l > 0 ? min(want / l, 1) : 0
        return RoadMatch(edge: edge, frac: frac, lat: a.lat + t * (b.lat - a.lat), lon: a.lon + t * (b.lon - a.lon),
                         bearing_deg: bearing(a, b), distance_m: 0)
    }

    /// `m` moved on by `meters` along the road, through junctions by the way that bends least (never back onto the twin edge). nil when
    /// the road ends (a dead end, or the edge of the loaded cells) before that: the car's position is then unknown.
    public func advance(_ m: RoadMatch, meters: Double) -> RoadMatch? {
        var edge = m.edge, frac = m.frac, left = max(meters, 0)
        for _ in 0..<400 {
            let len = graph.lengthM(edge), room = (1 - frac) * len
            if left <= room || len <= 0 { return locate(edge: edge, frac: len > 0 ? frac + left / len : frac) }
            left -= room
            let end = locate(edge: edge, frac: 1).bearing_deg, tw = graph.twin(edge)
            let next = graph.outEdges(graph.target(edge)).filter { $0 != tw }
                .min { MapMatcher.angle(end, locate(edge: $0, frac: 0).bearing_deg) < MapMatcher.angle(end, locate(edge: $1, frac: 0).bearing_deg) }
            guard let n = next else { return nil }
            edge = n; frac = 0
        }
        return nil
    }
}
