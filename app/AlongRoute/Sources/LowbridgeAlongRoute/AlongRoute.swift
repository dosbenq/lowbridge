// Stops along a route, ranked by minutes added to the trip (LB-063, docs/interfaces/along_route.md).
//
// 1. Candidates: places matching the query (a stop category, or a brand / any words) from the search index in a padded box around
//    each ~4 km chunk of the route line, kept when within `corridorM` of the line and ranked by that distance (at most `maxCandidates`).
// 2. Detour: `Engine.detours` times every candidate with two searches over the road graph, honouring the request's vehicle,
//    avoid options and departure time. Added minutes = time(route through the stop) - time(route), the best way to leave and
//    rejoin the route, with turn restrictions.
// 3. Rank by detour minutes (ties: where the detour leaves the route, earlier first) and return the best `n` within `maxDetourMin`.
import Foundation
import LowbridgeEngine
import LowbridgeSearch

/// What to look for: a stop category id (`StopCategories.all`) or words (a brand such as "Starbucks", or any name).
public enum StopQuery: Equatable {
    case category(String)
    case text(String)

    /// "coffee" and "gas station" are categories, "Starbucks" is text (`StopCategories.resolve`).
    public init(words: String) {
        if let c = StopCategories.resolve(words) { self = .category(c.id) } else { self = .text(words.trimmingCharacters(in: .whitespaces)) }
    }
    public var label: String {
        switch self { case .category(let id): return StopCategories.category(id: id)?.label ?? id; case .text(let t): return t }
    }
}

public enum AlongRouteQuery {
    /// Phrases (normalised words) that ask for places on the current route, matched at the start or the end of the typed text.
    static let phrases: [[String]] = [["on", "my", "route"], ["along", "my", "route"], ["on", "the", "route"], ["along", "the", "route"],
                                      ["on", "my", "way"], ["along", "my", "way"], ["on", "the", "way"], ["along", "the", "way"],
                                      ["on", "route"], ["along", "route"], ["en", "route"]]

    /// "coffee on my route", "along the way gas", "starbucks along the way" -> the query without the phrase; nil when the text has no
    /// such phrase or nothing else. Whole words only ("on the wayside" is not matched).
    public static func parse(_ typed: String) -> StopQuery? {
        var t = StopCategories.normaliseWords(typed)
        var found = false, changed = true
        while changed {
            changed = false
            for p in phrases.sorted(by: { $0.count > $1.count }) where t.count > p.count {
                if Array(t.suffix(p.count)) == p { t.removeLast(p.count); found = true; changed = true; break }
                if Array(t.prefix(p.count)) == p { t.removeFirst(p.count); found = true; changed = true; break }
            }
        }
        guard found, !t.isEmpty else { return nil }
        return StopQuery(words: t.joined(separator: " "))
    }
}

public struct AlongRouteStop: Equatable {
    public var id: Int, osm: String, name: String
    public var category: String?, categoryLabel: String?, brand: String?
    public var lat: Double, lon: Double
    /// Minutes added to the trip.
    public var detour_min: Double
    /// Metres from the route start (or the start of `alongRangeM`) where the detour leaves the route, and where it rejoins.
    public var distance_along_route_m: Double, rejoin_along_route_m: Double
    /// Straight-line metres from the stop to the route line.
    public var distance_from_route_m: Double
    public var on_route: Bool
    /// "+4 min" (at least +1 min for anything off the route), "on route" when it costs nothing.
    public var detourLabel: String { on_route ? "on route" : "+\(max(1, Int(detour_min.rounded()))) min" }
}

public struct AlongRouteResult {
    public var stops: [AlongRouteStop]
    public struct Timing { public var candidatesMs = 0.0, detoursMs = 0.0, totalMs = 0.0 }
    public var timing: Timing
    /// Places found in the corridor and sent to the detour search; how many of those were reachable within the maximum.
    public var candidates: Int, reachable: Int
}

/// Not thread safe (the search index is not): call from one queue, the one that owns `index`. The engine serialises its own requests.
public final class AlongRoute {
    public let engine: Engine, index: SearchIndex
    public static let maxCandidates = 100
    static let chunkM = 4000.0
    public init(engine: Engine, index: SearchIndex) { self.engine = engine; self.index = index }

    /// The `n` stops matching `query` that add the fewest minutes to `route` (at most `maxDetourMin`).
    /// - `request`: vehicle, options and departure time the route was made with (so detours honour them); default a car.
    /// - `alongRangeM`: only this part of the route counts (from where the driver is now, or one leg of a trip); distances in the result
    ///   are measured from its start.
    /// - `corridorM`: how far from the route line to look; default `5 m` per second of `maxDetourMin`, between 500 m and 6 km.
    public func stopsAlongRoute(route: Route, query: StopQuery, n: Int = 5, maxDetourMin: Double = 10, request: RouteRequest? = nil,
                                alongRangeM: ClosedRange<Double>? = nil, corridorM: Double? = nil, cancel: CancelToken? = nil) throws -> AlongRouteResult {
        let t0 = DispatchTime.now().uptimeNanoseconds
        func ms(_ a: UInt64, _ b: UInt64) -> Double { Double(b - a) / 1e6 }
        guard (1...50).contains(n), maxDetourMin > 0, maxDetourMin <= 60 else {
            throw SearchError.invalidQuery("n must be 1...50 and maxDetourMin 0...60")
        }
        let corridor = corridorM ?? min(max(maxDetourMin * 60 * 5, 500), 6000)
        let line = Polyline(route.geometry.coordinates.map { (lat: $0[1], lon: $0[0]) }, routeLength: route.distance_m)
        let lo = alongRangeM?.lowerBound ?? 0, hi = alongRangeM?.upperBound ?? route.distance_m
        // 1. candidates
        var found: [Int: (place: LowbridgeSearch.SearchResult, chunk: Int)] = [:]
        for (ci, ch) in line.chunkList.enumerated() where ch.alongEnd + corridor >= lo && ch.alongStart - corridor <= hi {
            if cancel?.isCancelled == true { throw RouteError.cancelled }
            let pad = corridor + 50, dLat = pad / 110_574, dLon = pad / (111_320 * cos(ch.midLat * .pi / 180))
            var q: SearchQuery
            switch query {
            case .category(let id): q = SearchQuery(text: "", kinds: [.poi], category: id)
            case .text(let t): q = SearchQuery(text: t, kinds: [.poi])
            }
            q.bbox = [ch.minLon - dLon, ch.minLat - dLat, ch.maxLon + dLon, ch.maxLat + dLat]
            for r in try index.places(matching: q).results where found[r.id] == nil { found[r.id] = (r, ci) }
        }
        // distance to the line decides who is a candidate
        var near: [(place: LowbridgeSearch.SearchResult, dist: Double)] = []
        for (_, f) in found {
            let hit = line.nearest(lat: f.place.location.lat, lon: f.place.location.lon, chunk: f.chunk)
            guard hit.dist <= corridor, hit.along >= lo - corridor, hit.along <= hi + corridor else { continue }
            near.append((f.place, hit.dist))
        }
        near.sort { ($0.dist, $0.place.id) < ($1.dist, $1.place.id) }
        if near.count > Self.maxCandidates { near.removeLast(near.count - Self.maxCandidates) }
        let t1 = DispatchTime.now().uptimeNanoseconds
        // 2. detours
        let pts = near.map { LowbridgeEngine.Coordinate(lat: $0.place.location.lat, lon: $0.place.location.lon) }
        let d = pts.isEmpty ? [] : try engine.detours(route: route, points: pts, request: request, maxDetourS: maxDetourMin * 60, alongRangeM: alongRangeM, cancel: cancel)
        let t2 = DispatchTime.now().uptimeNanoseconds
        // 3. rank
        var stops: [AlongRouteStop] = []
        for (i, c) in near.enumerated() {
            guard let x = d[i] else { continue }
            let p = c.place, tags = p.poi
            let cat: StopCategory? = { if case .category(let id) = query { return StopCategories.category(id: id) }
                return StopCategories.all.first { $0.matches(amenity: tags?.amenity ?? "", shop: tags?.shop ?? "", cuisine: tags?.cuisine ?? "", tourism: tags?.tourism ?? "") } }()
            stops.append(AlongRouteStop(id: p.id, osm: p.osm, name: p.name, category: cat?.id, categoryLabel: cat?.label, brand: tags?.brand,
                                        lat: p.location.lat, lon: p.location.lon, detour_min: (x.detour_s / 6).rounded() / 10,
                                        distance_along_route_m: x.leave_along_m.rounded(), rejoin_along_route_m: x.rejoin_along_m.rounded(),
                                        distance_from_route_m: c.dist.rounded(), on_route: x.on_route))
        }
        stops.sort { ($0.detour_min, $0.distance_along_route_m, $0.id) < ($1.detour_min, $1.distance_along_route_m, $1.id) }
        let t3 = DispatchTime.now().uptimeNanoseconds
        return AlongRouteResult(stops: Array(stops.prefix(n)), timing: .init(candidatesMs: ms(t0, t1), detoursMs: ms(t1, t2), totalMs: ms(t0, t3)),
                                candidates: near.count, reachable: stops.count)
    }
}

/// The route line in local planar metres, with the cumulative distance (scaled to the route's own length) and ~4 km chunks.
struct Polyline {
    let pts: [(lat: Double, lon: Double)], cosLat: Double, x: [Double], y: [Double], cum: [Double]
    private(set) var chunkList: [Chunk] = []
    init(_ pts: [(lat: Double, lon: Double)], routeLength: Double) {
        self.pts = pts
        let cl = cos((pts.first?.lat ?? 0) * .pi / 180)
        let xs = pts.map { $0.lon * 111_320 * cl }, ys = pts.map { $0.lat * 110_574 }
        var c = [0.0]
        for i in 1..<max(pts.count, 1) { c.append(c[i - 1] + ((xs[i] - xs[i - 1]) * (xs[i] - xs[i - 1]) + (ys[i] - ys[i - 1]) * (ys[i] - ys[i - 1])).squareRoot()) }
        let scale = (c.last ?? 0) > 0 && routeLength > 0 ? routeLength / c.last! : 1
        cosLat = cl; x = xs; y = ys
        cum = c.map { $0 * scale }
        chunkList = chunks(maxLength: AlongRoute.chunkM)
    }
    struct Chunk { var first: Int, last: Int, alongStart: Double, alongEnd: Double, minLat: Double, maxLat: Double, minLon: Double, maxLon: Double
        var midLat: Double { (minLat + maxLat) / 2 } }
    /// Segment ranges i in first..<last (segment i joins points i and i+1).
    func chunks(maxLength: Double) -> [Chunk] {
        var out: [Chunk] = [], i = 0
        while i < pts.count - 1 {
            var j = i + 1
            while j < pts.count - 1 && cum[j] - cum[i] < maxLength { j += 1 }
            let seg = pts[i...j]
            out.append(Chunk(first: i, last: j, alongStart: cum[i], alongEnd: cum[j], minLat: seg.map(\.lat).min()!, maxLat: seg.map(\.lat).max()!,
                             minLon: seg.map(\.lon).min()!, maxLon: seg.map(\.lon).max()!))
            i = j
        }
        return out
    }
    /// Nearest point of the line to (lat, lon) among the chunk and its neighbours: distance in metres and distance along the route.
    func nearest(lat: Double, lon: Double, chunk: Int) -> (dist: Double, along: Double) {
        let ch = chunkList
        let from = ch[max(chunk - 1, 0)].first, to = ch[min(chunk + 1, ch.count - 1)].last
        let px = lon * 111_320 * cosLat, py = lat * 110_574
        var best = (dist: Double.infinity, along: 0.0)
        for i in from..<to {
            let dx = x[i + 1] - x[i], dy = y[i + 1] - y[i], l2 = dx * dx + dy * dy
            let t = l2 > 0 ? min(max(((px - x[i]) * dx + (py - y[i]) * dy) / l2, 0), 1) : 0
            let ex = x[i] + t * dx - px, ey = y[i] + t * dy - py, d = (ex * ex + ey * ey).squareRoot()
            if d < best.dist { best = (d, cum[i] + t * (cum[i + 1] - cum[i])) }
        }
        return best
    }
}
