// Which parts of a cell set have roads between them, so a trip with none (Honolulu to Hilo, Seattle to Anchorage) is answered before
// anything is downloaded. The table is made offline from the cells by scripts/ww/cell_components.py.
import Foundation

public struct CellConnectivity {
    public let zoom: Int, nodes: Int, edges: Int
    /// Components with roads in a local tile, for the tiles that are not purely in the largest one (component 0).
    let tiles: [String: Set<Int>]

    public init(json: Data) throws {
        struct File: Decodable {
            struct G: Decodable { var nodes: Int, edges: Int }
            var graph: G, zoom: Int, tiles: [String: [Int]]
        }
        let f = try JSONDecoder().decode(File.self, from: json)
        zoom = f.zoom; nodes = f.graph.nodes; edges = f.graph.edges
        tiles = f.tiles.mapValues(Set.init)
    }

    /// The table was made from this cell set. Component numbers mean nothing for another one.
    public func describes(_ index: CellIndex) -> Bool {
        (index.graph["nodes"] as? NSNumber)?.intValue == nodes && (index.graph["edges"] as? NSNumber)?.intValue == edges
            && index.levels["local"]?.zoom == zoom
    }

    /// Every component a road within `km` of the point can belong to; empty when no cell is near.
    func components(near c: Coordinate, _ index: CellIndex, km: Double) -> Set<Int> {
        var out = Set<Int>()
        let dlat = km / 110.574, dlon = km / (111.320 * cos(c.lat * .pi / 180))
        for sy in [-1.0, 0, 1] { for sx in [-1.0, 0, 1] {
            let t = cellTile(lat: c.lat + sy * dlat, lon: c.lon + sx * dlon, zoom: zoom)
            guard index.exists("local", t.x, t.y) else { continue }
            out.formUnion(tiles["\(t.x)/\(t.y)"] ?? [0])
        } }
        return out
    }

    /// False only when it is certain: both points have cells around them and no component has roads near both. A point can snap to a road
    /// up to 500 m away, so the tiles within 1 km are asked.
    public func mayConnect(_ a: Coordinate, _ b: Coordinate, _ index: CellIndex) -> Bool {
        guard describes(index) else { return true }
        let x = components(near: a, index, km: 1), y = components(near: b, index, km: 1)
        return x.isEmpty || y.isEmpty || !x.isDisjoint(with: y)
    }
}
