// Stops along a route, ranked by minutes added to the trip (LB-063, docs/interfaces/along_route.md).
//
// 1. Candidates: places matching the query (a stop category, or a brand / any words) from the search index in a padded box around
//    each ~4 km chunk of the route line, kept when within `corridorM` of the line and ranked by that distance: the nearest `maxCandidates`, plus a quota per route stretch and per maneuver (#178).
// 2. Detour: `Engine.detours` times every candidate with two searches over the road graph, honouring the request's vehicle,
//    avoid options and departure time. Added minutes = time(route through the stop) - time(route), the best way to leave and
//    rejoin the route, with turn restrictions; `detour_min` is the search cost (ranking), `detour_real_min` the clock time (display, #179).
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

/// How `stopsAlongRoute` lists the best `n` stops: `.detour` (default, search-along-route) fewest added minutes first; `.alongRoute`
/// (corridor stops, PL-6) the same stops in driving order, by `distance_along_route_m`.
public enum StopOrder: Equatable { case detour, alongRoute }

public struct AlongRouteStop: Equatable {
    public var id: Int, osm: String, name: String
    public var category: String?, categoryLabel: String?, brand: String?
    public var lat: Double, lon: Double
    /// Minutes added to the trip as the search costs them: what the list is ranked by. With an `avoid_*` option on it includes the
    /// penalty for a detour over a road the driver asked to avoid, so it can be far larger than the clock time. Show `detour_real_min`.
    public var detour_min: Double
    /// Real added clock minutes (0.1 resolution): the same detour timed with the edges' travel times, without avoid penalties.
    /// Never above `detour_min`, equal to it when no avoid option is on.
    public var detour_real_min: Double
    /// Metres from the route start (or the start of `alongRangeM`) where the detour leaves the route, and where it rejoins.
    public var distance_along_route_m: Double, rejoin_along_route_m: Double
    /// Straight-line metres from the stop to the route line.
    public var distance_from_route_m: Double
    public var on_route: Bool
    /// "+4 min" from the real clock minutes (at least +1 min for anything off the route), "on route" when it costs nothing.
    public var detourLabel: String { on_route ? "on route" : "+\(max(1, Int(detour_real_min.rounded()))) min" }
}

public struct AlongRouteResult {
    public var stops: [AlongRouteStop]
    public struct Timing { public var candidatesMs = 0.0, detoursMs = 0.0, totalMs = 0.0 }
    public var timing: Timing
    /// Places found in the corridor and sent to the detour search; how many of those were reachable within the maximum.
    public var candidates: Int, reachable: Int
    /// The place ids sent to the detour search, in the order they were chosen.
    var candidateIds: [Int] = []
}

/// Not thread safe (the search index is not): call from one queue, the one that owns `index`. The engine serialises its own requests.
public final class AlongRoute {
    public let engine: Engine, index: SearchIndex
    /// The nearest places to the route line that always go to the detour search.
    public static let maxCandidates = 100
    /// Candidates kept on top of the nearest ones (#178): the nearest `perBucket` in each `chunkM` stretch of the route, and the nearest
    /// `perJunction` to each route maneuver (turn, exit, ramp), so a place at a junction is not lost to a dense stretch; at most `maxTotal`.
    public static let perBucket = 6, perJunction = 3, maxTotal = 160
    static let chunkM = 4000.0
    /// false: only the nearest `maxCandidates` (the behaviour before #178), kept to compare.
    public var junctionAwareCandidates = true
    public init(engine: Engine, index: SearchIndex) { self.engine = engine; self.index = index }

    /// The `n` stops matching `query` that add the fewest minutes to `route` (at most `maxDetourMin`).
    /// - `request`: vehicle, options and departure time the route was made with (so detours honour them); default a car.
    /// - `alongRangeM`: only this part of the route counts (from where the driver is now, or one leg of a trip); distances in the result
    ///   are measured from its start.
    /// - `corridorM`: how far from the route line to look; default `5 m` per second of `maxDetourMin`, between 500 m and 6 km.
    public func stopsAlongRoute(route: Route, query: StopQuery, n: Int = 5, maxDetourMin: Double = 10, request: RouteRequest? = nil,
                                alongRangeM: ClosedRange<Double>? = nil, corridorM: Double? = nil, cancel: CancelToken? = nil,
                                order: StopOrder = .detour) throws -> AlongRouteResult {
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
            // a charger tagged as not for public use is never offered as a stop, whatever words found it
            for r in try index.places(matching: q).results where found[r.id] == nil && !ChargerDirectory.isRestricted(osm: r.osm) { found[r.id] = (r, ci) }
        }
        let pool = candidatePool(found.values.map { ($0.place, $0.chunk) }, line: line, corridor: corridor, lo: lo, hi: hi)
        let near = junctionAwareCandidates ? Self.select(pool, line: line, maneuvers: route.maneuvers, corridor: corridor, lo: lo, hi: hi) : Array(pool.prefix(Self.maxCandidates))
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
                                        detour_real_min: (x.detour_real_s / 6).rounded() / 10,
                                        distance_along_route_m: x.leave_along_m.rounded(), rejoin_along_route_m: x.rejoin_along_m.rounded(),
                                        distance_from_route_m: c.dist.rounded(), on_route: x.on_route))
        }
        stops.sort { ($0.detour_min, $0.distance_along_route_m, $0.id) < ($1.detour_min, $1.distance_along_route_m, $1.id) }
        let t3 = DispatchTime.now().uptimeNanoseconds
        var best = Array(stops.prefix(n))
        // PL-6: the same best `n`, listed in driving order (corridor stops). The ranking and the cut-off above do not change.
        if order == .alongRoute { best.sort { ($0.distance_along_route_m, $0.detour_min, $0.id) < ($1.distance_along_route_m, $1.detour_min, $1.id) } }
        return AlongRouteResult(stops: best, timing: .init(candidatesMs: ms(t0, t1), detoursMs: ms(t1, t2), totalMs: ms(t0, t3)),
                                candidates: near.count, reachable: stops.count, candidateIds: near.map(\.place.id))
    }

    struct Candidate { var place: LowbridgeSearch.SearchResult, dist: Double, along: Double }

    /// Every place within `corridor` of the line (and of the window), nearest first (ties by id).
    func candidatePool(_ found: [(LowbridgeSearch.SearchResult, Int)], line: Polyline, corridor: Double, lo: Double, hi: Double) -> [Candidate] {
        var pool: [Candidate] = []
        for (place, chunk) in found {
            let hit = line.nearest(lat: place.location.lat, lon: place.location.lon, chunk: chunk)
            guard hit.dist <= corridor, hit.along >= lo - corridor, hit.along <= hi + corridor else { continue }
            pool.append(Candidate(place: place, dist: hit.dist, along: hit.along))
        }
        pool.sort { ($0.dist, $0.place.id) < ($1.dist, $1.place.id) }
        return pool
    }

    /// The candidates sent to the detour search: the `maxCandidates` nearest to the line, then (#178) the nearest `perBucket` of every
    /// `chunkM` stretch of the route and the nearest `perJunction` to each maneuver, up to `maxTotal`. A place a little farther from the
    /// line than a hundred others can still be a short detour at an exit or a junction; straight-line distance alone drops it.
    static func select(_ pool: [Candidate], line: Polyline, maneuvers: [Maneuver], corridor: Double, lo: Double, hi: Double) -> [Candidate] {
        var chosen = Array(pool.prefix(maxCandidates)), taken = Set(chosen.map(\.place.id))
        func add(_ c: Candidate) { if chosen.count < maxTotal && taken.insert(c.place.id).inserted { chosen.append(c) } }
        var perBucketCount: [Int: Int] = [:]
        for c in pool.dropFirst(maxCandidates) {  // nearest first
            let b = Int(c.along / chunkM)
            if perBucketCount[b, default: 0] < perBucket { perBucketCount[b, default: 0] += 1; add(c) }
        }
        for m in maneuvers where m.type != "depart" && m.type != "arrive" && m.geometry_index < line.cum.count {
            let al = line.cum[m.geometry_index]
            guard al >= lo - corridor, al <= hi + corridor else { continue }
            let mx = m.location.lon * 111_320 * line.cosLat, my = m.location.lat * 110_574
            var best: [(d: Double, c: Candidate)] = []
            for c in pool where abs(c.along - al) <= corridor + 500 && !taken.contains(c.place.id) {  // the ones not yet chosen
                let dx = c.place.location.lon * 111_320 * line.cosLat - mx, dy = c.place.location.lat * 110_574 - my
                best.append(((dx * dx + dy * dy).squareRoot(), c))
            }
            best.sort { ($0.d, $0.c.place.id) < ($1.d, $1.c.place.id) }
            for x in best.prefix(perJunction) { add(x.c) }
        }
        return chosen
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
