// How a junction crossing is named in the driving history (LB-048), by OSM ids, so that it means the same on every graph:
//   context  "<osm node id>/<incoming way id>/<arrival sector>"   where the car arrives
//   choice   "<outgoing way id>/<departure sector>"               which way it left
// A sector is the edge's compass bearing at the node in 45 degree steps (0 = north, 1 = north-east, ...). The way ids
// alone cannot tell a left from a right turn onto a through road (both edges of that road carry the same way id), nor
// the two directions of an approach, so the sector is the direction part of the key.
import Foundation

extension Graph {
    /// Sector of the first (`end: false`) or last segment of edge e.
    func historySector(_ e: Int, end: Bool) -> Int {
        let pts = shape(e)
        guard pts.count > 1 else { return 0 }
        let (a, b) = end ? (pts[pts.count - 2], pts[pts.count - 1]) : (pts[0], pts[1])
        let c = cos((a.lat + b.lat) / 2 * .pi / 180)
        let d = atan2((b.lon - a.lon) * 111_320 * c, (b.lat - a.lat) * 110_574) * 180 / .pi
        let deg = (d + 360).truncatingRemainder(dividingBy: 360).rounded()
        return Int(((deg + 22.5).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 45)
    }

    /// Context of arriving over edge a; nil when the graph has no OSM node ids.
    public func historyContext(_ a: Int) -> String? {
        nodeOsmId(target(a)).map { "\($0)/\(wayId(a))/\(historySector(a, end: true))" }
    }
    /// Choice of leaving over edge b.
    public func historyChoice(_ b: Int) -> String { "\(wayId(b))/\(historySector(b, end: false))" }
}
