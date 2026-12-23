import Foundation
import LowbridgeEngine

/// Live traffic drawn on the map (NAV-23, US-21): which flow tiles the visible map needs, when to fetch them, what to draw.
/// The tiles are TomTom Orbis flow tiles, the same ones rerouting uses, fetched through the same `LiveTraffic` (one in-memory cache,
/// bounded by Cache-Control; no key, no request). No network or map code here: the app passes the view and the client, and gets back
/// GeoJSON for one map source. Nothing is written to disk. The decoded lines are held in memory for at most `display_s` after their
/// tile was fetched (see docs/interfaces/traffic.md, "Traffic on the map").
///
/// Budget (the free tier is 200,000 tiles a month, rerouting uses about 280 requests per driving hour): the layer exists from map zoom
/// 12 (a zoom-12 tile is the unit, so a view holds at most a handful), asks for at most `maxTiles` nearest the view centre, never
/// asks for a tile again within `refresh_s`, asks again only while the car or the driver's finger moves the map (a parked phone sends
/// nothing), never in the background, redraws free from tiles rerouting just fetched, and stops at `hourlyCap` of its own requests in
/// any rolling hour.

/// How badly a stretch of road is slowed. Free flow is not drawn: the map shows only what is worse than usual.
public enum TrafficClass: Int, Sendable, Comparable {
    case slow = 1, heavy, stopped, closed
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    /// Speed as a share of free flow (TomTom's `relative_speed`): under 20% stopped, under 45% heavy, under 70% slow.
    public static func of(relative: Double?, closed: Bool) -> TrafficClass? {
        if closed { return .closed }
        guard let r = relative else { return nil }
        return r < 0.2 ? .stopped : r < 0.45 ? .heavy : r < 0.7 ? .slow : nil
    }
    public var label: String { ["", "Slow", "Heavy", "Stopped", "Closed"][rawValue] }
}

/// One direction of a road stretch, in travel order.
public struct TrafficSegment: Sendable {
    public var cls: TrafficClass
    public var points: [(lat: Double, lon: Double)]
    var key: String?  // the OpenLR reference: with the start point it drops repeats across tiles
}

public struct TrafficMapPolicy: Sendable {
    public var minZoom = 12.0       // map zoom: below it the layer is off and nothing is requested
    public var maxTiles = 8         // zoom-12 tiles asked for in one pass, nearest the view centre first
    public var refresh_s = 300.0    // a tile fetched less than this long ago is not asked for again
    public var display_s = 600.0    // lines older than this since their tile was fetched are dropped from the map
    public var retry_s = 60.0       // after a failed (or empty) answer for a tile
    public var hourlyCap = 100      // the layer's own requests in any rolling hour (rerouting's ~280 are separate: total stays under 400)
    public var maxHalfSpan_m = 12_000.0  // a tilted follow camera sees far: only this far from the centre counts
    public init() {}
}

/// What the map shows now.
public struct TrafficMapView: Sendable, Equatable {
    public var south: Double, west: Double, north: Double, east: Double, lat: Double, lon: Double, zoom: Double
    public init(south: Double, west: Double, north: Double, east: Double, lat: Double, lon: Double, zoom: Double) {
        self.south = south; self.west = west; self.north = north; self.east = east; self.lat = lat; self.lon = lon; self.zoom = zoom
    }
}

public enum TrafficMap {
    /// The zoom-12 tiles the view needs, nearest the centre first, at most `policy.maxTiles`; none below `policy.minZoom`.
    public static func visibleTiles(_ v: TrafficMapView, policy: TrafficMapPolicy = .init()) -> [TileID] {
        guard v.zoom >= policy.minZoom else { return [] }
        let dLat = policy.maxHalfSpan_m / 110_574, dLon = policy.maxHalfSpan_m / (111_320 * max(cos(v.lat * .pi / 180), 0.05))
        let s = max(v.south, v.lat - dLat), n = min(v.north, v.lat + dLat), w = max(v.west, v.lon - dLon), e = min(v.east, v.lon + dLon)
        guard s <= n, w <= e else { return [] }
        let a = TileID.containing(lat: n, lon: w, z: Engine.flowZoom), b = TileID.containing(lat: s, lon: e, z: Engine.flowZoom)
        var tiles: [(TileID, Double)] = []
        for x in a.x...max(a.x, b.x) { for y in a.y...max(a.y, b.y) {
            let id = TileID(z: Engine.flowZoom, x: x, y: y), t = id.bounds
            let dy = ((t.s + t.n) / 2 - v.lat) * 110_574, dx = ((t.w + t.e) / 2 - v.lon) * 111_320 * cos(v.lat * .pi / 180)
            tiles.append((id, dx * dx + dy * dy))
        } }
        return tiles.sorted { $0.1 < $1.1 }.prefix(policy.maxTiles).map(\.0)
    }

    /// The slowed and closed stretches in one flow tile.
    public static func segments(_ data: Data, tile: TileID) -> [TrafficSegment] {
        guard let pieces = try? MVT.flowPieces(data, tile: tile) else { return [] }
        return pieces.compactMap { p in
            guard p.points.count >= 2, let c = TrafficClass.of(relative: p.relativeSpeed, closed: p.closed) else { return nil }
            return TrafficSegment(cls: c, points: p.points.map { (lat: $0.lat, lon: $0.lon) }, key: p.openlr)
        }
    }

    /// GeoJSON for the map source: LineStrings in travel order with `c` (the class number). A line that two tiles both carry (same
    /// OpenLR, starts within 15 m) is drawn once.
    public static func geoJSON(_ segments: [TrafficSegment]) -> Data { build(segments).data }

    static func build(_ segments: [TrafficSegment]) -> (data: Data, drawn: Int) {
        var drawn = 0, starts: [String: [(lat: Double, lon: Double)]] = [:], out = "{\"type\":\"FeatureCollection\",\"features\":["
        var first = true
        for s in segments.sorted(by: { $0.cls < $1.cls }) {  // the worse a class, the later it is drawn
            if let k = s.key, let a = s.points.first {
                let c = cos(a.lat * .pi / 180)
                if starts[k]?.contains(where: { hypot(($0.lat - a.lat) * 110_574, ($0.lon - a.lon) * 111_320 * c) < 15 }) == true { continue }
                starts[k, default: []].append(a)
            }
            if !first { out += "," }
            first = false; drawn += 1
            out += "{\"type\":\"Feature\",\"properties\":{\"c\":\(s.cls.rawValue)},\"geometry\":{\"type\":\"LineString\",\"coordinates\":["
            out += s.points.map { String(format: "[%.6f,%.6f]", $0.lon, $0.lat) }.joined(separator: ",")
            out += "]}}"
        }
        return (Data((out + "]}").utf8), drawn)
    }
}

public extension LiveTraffic {
    /// Tiles for the map layer: cache hits are free, misses are requested; `sent` is how many requests went out.
    func mapTiles(_ ids: [TileID], key: String) async -> (tiles: [(id: TileID, data: Data, fetched: Double)], sent: Int) {
        await fetch(ids, key: key)
    }
    /// The tiles among `ids` that rerouting (or an earlier pass) fetched and that are still within max-age. No request.
    func mapTilesCached(_ ids: [TileID]) -> [(id: TileID, data: Data, fetched: Double)] { cachedTiles(ids) }
}

/// The lines the map shows, per tile, and the rules for asking for more. One instance per map; calls are serialised by the actor.
public actor TrafficMapStore {
    public struct Frame: Sendable {
        public var geojson: Data
        public var tiles = 0            // tiles with lines drawn (including tiles with none slowed)
        public var segments = 0
        public var newest: Double?      // when the newest tile was fetched (seconds since 1970)
        public var sent = 0             // requests this pass sent
        public var paused = false       // wanted tiles but the hourly cap held them back
        public var hidden = false       // below the layer's minimum zoom, or no key
    }
    struct Entry { var fetched: Double; var segments: [TrafficSegment] }

    public let policy: TrafficMapPolicy
    private var entries: [TileID: Entry] = [:]
    private var lastTry: [TileID: Double] = [:]
    private var sentLog: [Double] = []
    private let clock: @Sendable () -> Double
    public private(set) var totalSent = 0

    public init(policy: TrafficMapPolicy = .init(), clock: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 }) {
        self.policy = policy; self.clock = clock
    }

    /// Requests the layer sent in the last hour.
    public func sentLastHour() -> Int { let now = clock(); return sentLog.filter { now - $0 < 3600 }.count }
    public func clear() { entries = [:]; lastTry = [:] }

    /// One pass. `active`: the car or the driver moved the map since the layer last asked (a parked, untouched map asks for nothing it already
    /// has). `peekOnly`: no request at all, only tiles the client already holds (called right after rerouting fetched its corridor).
    public func update(live: LiveTraffic, key: String?, view: TrafficMapView, active: Bool, peekOnly: Bool = false) async -> Frame {
        let now = clock()
        sentLog.removeAll { now - $0 >= 3600 }
        entries = entries.filter { now - $0.value.fetched < policy.display_s }
        guard let key, !key.isEmpty, view.zoom >= policy.minZoom else {
            var f = Frame(geojson: TrafficMap.geoJSON([])); f.hidden = true; return f
        }
        let visible = TrafficMap.visibleTiles(view, policy: policy)
        func store(_ t: (id: TileID, data: Data, fetched: Double)) {
            if let e = entries[t.id], e.fetched >= t.fetched { return }
            entries[t.id] = Entry(fetched: t.fetched, segments: TrafficMap.segments(t.data, tile: t.id))
        }
        let held = await live.mapTilesCached(visible)
        for t in held { store(t) }
        var sent = 0, paused = false
        if !peekOnly {
            let heldIDs = Set(held.map(\.id))
            // Nothing is asked for unless something moved: a parked, untouched map keeps (then drops) what it has.
            var want = active ? visible.filter { id in
                !heldIDs.contains(id) && now - (lastTry[id] ?? -.infinity) >= policy.retry_s
                    && (entries[id].map { now - $0.fetched >= policy.refresh_s } ?? true)
            } : []
            let room = max(policy.hourlyCap - sentLog.count, 0)
            if want.count > room { paused = true; want = Array(want.prefix(room)) }
            if !want.isEmpty {
                for id in want { lastTry[id] = now }
                let r = await live.mapTiles(want, key: key)
                sent = r.sent; totalSent += r.sent
                sentLog += [Double](repeating: now, count: r.sent)
                for t in r.tiles { store(t) }
            }
        }
        let lines = entries.values.flatMap(\.segments)
        let built = TrafficMap.build(lines)
        var f = Frame(geojson: built.data)
        f.tiles = entries.count; f.segments = built.drawn; f.newest = entries.values.map(\.fetched).max(); f.sent = sent; f.paused = paused
        return f
    }
}
