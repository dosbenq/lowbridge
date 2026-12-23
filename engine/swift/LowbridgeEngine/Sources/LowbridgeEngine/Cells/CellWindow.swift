// A window of graph cells around a car with no planned route (NAV-17): which local cells to hold, when to change them, and the joined graph
// of what is held. Free drive (the speed limit, signs and warnings of the road ahead) runs on that graph, so it needs only the roads
// near the car, not a whole trip. Pure geometry here, so `swift test` covers it; the app supplies the fetcher and the thread.
import Foundation

/// Which local cells a car at a point, heading some way, should hold. Memory is the limit (a local cell is up to 5.7 MB stored): a car in
/// the middle of a cell holds that one; near an edge, or heading to one, it holds the neighbour as well. Never more than `maxTiles`.
public struct CellWindowPolicy {
    /// A neighbour is wanted when its edge is within this of the car (m). The horizon looks 2 km ahead; the rest is the time to fetch,
    /// decode and join (`seconds` at `speed`), see `margin(speed_mps:)`.
    public var margin_m = 3500.0
    /// A cell is wanted when the car's heading line reaches it within this distance (m).
    public var ahead_m = 9000.0
    /// A held cell is kept while the car is within this of it (m), wider than `margin_m` so a drive along a cell edge does not swap.
    public var keep_m = 8000.0
    public var maxTiles = 4
    /// Time the app needs to fetch, decode and join a window (s); the margin grows with speed by this much.
    public var loadSeconds = 12.0
    public init() {}

    public func margin(speed_mps: Double?) -> Double { margin_m + max(speed_mps ?? 0, 0) * loadSeconds }

    /// The cells to hold now. `held` are the ones held already: they stay while within `keep_m`, so the answer changes only when the car
    /// nears a cell it does not hold (or leaves one for good). Cells that have no file are left out. Ordered nearest first.
    public func wanted(lat: Double, lon: Double, heading_deg: Double?, speed_mps: Double?, zoom: Int, held: Set<CellTile> = [],
                       exists: (CellTile) -> Bool) -> [CellTile] {
        let m = margin(speed_mps: speed_mps)
        var points = [(lat, lon)]
        let dLat = m / 110_574, dLon = m / (111_320 * max(cos(lat * .pi / 180), 0.05))
        for (a, b) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)] { points.append((lat + a * dLat, lon + b * dLon)) }
        if let h = heading_deg, h >= 0, (speed_mps ?? 1) >= 1 {  // a stopped car has no direction
            let r = h * .pi / 180
            for d in stride(from: m, through: max(ahead_m, m), by: m) {
                points.append((lat + d * cos(r) / 110_574, lon + d * sin(r) / (111_320 * max(cos(lat * .pi / 180), 0.05))))
            }
        }
        var want: [CellTile] = []
        for p in points { let t = cellTile(lat: p.0, lon: p.1, zoom: zoom); if !want.contains(t), exists(t) { want.append(t) } }
        let keep = held.filter { distance_m(lat, lon, $0, zoom: zoom) <= keep_m && !want.contains($0) }
        let all = (want + keep.sorted()).sorted { (distance_m(lat, lon, $0, zoom: zoom), $0) < (distance_m(lat, lon, $1, zoom: zoom), $1) }
        return Array(all.prefix(maxTiles))
    }

    /// Whether the window should be rebuilt: some wanted cell is not held. (A held cell that is merely no longer wanted waits until a
    /// rebuild is needed anyway: the join costs more than the memory it frees.)
    public func needsRebuild(wanted: [CellTile], held: Set<CellTile>) -> Bool { !Set(wanted).isSubset(of: held) }

    /// Metres from the point to the cell's rectangle (0 inside).
    public func distance_m(_ lat: Double, _ lon: Double, _ t: CellTile, zoom: Int) -> Double {
        let b = Self.bounds(t, zoom: zoom)
        let la = min(max(lat, b.south), b.north), lo = min(max(lon, b.west), b.east)
        let dy = (lat - la) * 110_574, dx = (lon - lo) * 111_320 * cos(lat * .pi / 180)
        return (dx * dx + dy * dy).squareRoot()
    }

    public static func bounds(_ t: CellTile, zoom: Int) -> (south: Double, north: Double, west: Double, east: Double) {
        let n = Double(1 << zoom)
        func lat(_ y: Double) -> Double { atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi }
        return (lat(Double(t.y) + 1), lat(Double(t.y)), Double(t.x) / n * 360 - 180, Double(t.x + 1) / n * 360 - 180)
    }
}

/// The joined graph of a set of local cells and what it was made of.
public struct CellWindowGraph {
    public let engine: Engine
    public let tiles: Set<CellTile>
    public let stats: JoinStats
    /// Seconds spent fetching, decoding and joining.
    public let fetch_s: Double, decode_s: Double, join_s: Double, total_s: Double
}

/// Builds windows from a `CellStore`. Blocking (the store's fetcher may be): call it from a queue of its own. Holds no graph itself: the
/// caller keeps the one it is using, and lets go of it when the next arrives.
public final class CellWindow {
    public let store: CellStore
    public let zoom: Int
    public var policy = CellWindowPolicy()

    public init(store: CellStore) throws {
        guard let z = store.index.levels["local"]?.zoom else { throw CellError.notACell }
        self.store = store; zoom = z
    }

    public func wanted(lat: Double, lon: Double, heading_deg: Double?, speed_mps: Double?, held: Set<CellTile> = []) -> [CellTile] {
        policy.wanted(lat: lat, lon: lon, heading_deg: heading_deg, speed_mps: speed_mps, zoom: zoom, held: held) { self.store.index.exists("local", $0.x, $0.y) }
    }

    /// Fetches, decodes and joins `tiles` (local level only: free drive reads no highway cells; a road that leaves the window ends at its
    /// edge). nil when none of them has a file.
    public func build(_ tiles: [CellTile], cancel: CancelToken? = nil) throws -> CellWindowGraph? {
        guard !tiles.isEmpty else { return nil }
        let f0 = store.fetchSeconds, d0 = store.decodeSeconds, t0 = DispatchTime.now().uptimeNanoseconds
        try store.prefetch(tiles.sorted().map { ("local", $0) }, cancel: cancel)
        var files: [CellFile] = []
        for t in tiles.sorted() { if let c = try store.cell("local", t.x, t.y) { files.append(c) } }
        guard !files.isEmpty else { return nil }
        #if canImport(Darwin)
        if store.scratchDirectory != nil { malloc_zone_pressure_relief(nil, 0) }
        #endif
        let (g, st) = try CellJoin.join(files, scratch: store.scratchDirectory)
        #if canImport(Darwin)
        if store.scratchDirectory != nil { malloc_zone_pressure_relief(nil, 0) }
        #endif
        let total = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
        return CellWindowGraph(engine: Engine(graph: g), tiles: Set(tiles), stats: st, fetch_s: store.fetchSeconds - f0,
                               decode_s: store.decodeSeconds - d0, join_s: st.seconds, total_s: total)
    }
}
