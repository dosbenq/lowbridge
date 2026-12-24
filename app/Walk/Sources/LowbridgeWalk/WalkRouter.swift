import Foundation

/// Where tiles come from: the app reads them from the bucket and keeps them on the phone; tests read a folder.
public protocol WalkTileSource: Sendable {
    /// The decoded (un-xz'd) bytes of a zoom-12 tile, or nil when there is no tile there (no walkable way, or no walking data).
    func tile(_ id: TileID) async throws -> Data?
}

public struct FolderTileSource: WalkTileSource {
    public let root: URL
    public init(root: URL) { self.root = root }
    public func tile(_ id: TileID) async throws -> Data? { try? Data(contentsOf: root.appendingPathComponent("\(id.x)/\(id.y).walk")) }
}

public enum WalkError: Error, Equatable {
    /// Further apart than a walk is planned for.
    case tooFar(straight_m: Double)
    /// No walking data near the start or the destination.
    case noData
    case nothingNear(start: Bool)
    case noRoute
}

public struct WalkOptions: Sendable {
    public var speed_mps = 1.3
    public var maxStraight_m = 15_000.0
    public var reach_m = 250.0
    public init() {}
}

public struct WalkRouter: Sendable {
    public let source: WalkTileSource
    public var options: WalkOptions

    public init(source: WalkTileSource, options: WalkOptions = WalkOptions()) {
        self.source = source; self.options = options
    }

    public func route(from start: WalkPoint, to end: WalkPoint) async throws -> WalkRoute {
        let straight = metres(start, end)
        guard straight <= options.maxStraight_m else { throw WalkError.tooFar(straight_m: straight) }
        var loaded: [TileID: WalkTile] = [:]
        var asked = Set<TileID>()
        var failure = WalkError.noData
        // Twice: a corridor around the two ends first, a much wider one when that holds no way through.
        for margin in [max(600, 0.25 * straight), max(2_500, 0.6 * straight)] {
            let want = Self.tiles(start, end, margin_m: margin).filter { !asked.contains($0) }
            for id in want {
                try Task.checkCancellation()
                asked.insert(id)
                if let d = try await source.tile(id) { loaded[id] = try WalkTile(d) }
            }
            if loaded.isEmpty { continue }
            let graph = WalkGraph(loaded.keys.sorted { ($0.x, $0.y) < ($1.x, $1.y) }.map { loaded[$0]! })
            do { return try Self.search(graph, from: start, to: end, options: options) } catch let e as WalkError { failure = e }
        }
        throw failure
    }

    static func tiles(_ a: WalkPoint, _ b: WalkPoint, margin_m: Double) -> [TileID] {
        let dLat = margin_m / 111_320, dLon = dLat / max(0.2, cos(a.lat * .pi / 180))
        let nw = WalkTile.tile(of: WalkPoint(lat: max(a.lat, b.lat) + dLat, lon: min(a.lon, b.lon) - dLon))
        let se = WalkTile.tile(of: WalkPoint(lat: min(a.lat, b.lat) - dLat, lon: max(a.lon, b.lon) + dLon))
        return (nw.x...se.x).flatMap { x in (nw.y...se.y).map { TileID(x: x, y: $0) } }
    }

    // MARK: cost

    /// How much longer a metre of this way is taken to be than a metre of footpath: what a walker would rather not do.
    static func dislike(_ w: WalkGraph.Way) -> Double {
        var f: Double
        switch w.kind {
        case .footway, .sidewalk, .pedestrian, .crossing: f = 1
        case .path, .cycleway: f = 1.05
        case .steps: f = 1.3
        case .track: f = 1.25
        case .livingStreet: f = 1.05
        case .residential: f = w.bits.sidewalk == .yes ? 1.05 : 1.2
        case .service: f = w.bits.contains(.minor) ? 1.35 : 1.25
        case .unclassified: f = w.bits.sidewalk == .yes ? 1.1 : 1.4
        case .tertiary: f = [.yes: 1.1, .unknown: 1.45, .no: 1.9, .separate: 1.9][w.bits.sidewalk]!
        case .secondary: f = [.yes: 1.2, .unknown: 1.9, .no: 2.8, .separate: 2.8][w.bits.sidewalk]!
        case .primary: f = [.yes: 1.3, .unknown: 2.4, .no: 3.5, .separate: 3.5][w.bits.sidewalk]!
        case .trunk: f = [.yes: 1.6, .unknown: 4, .no: 6, .separate: 6][w.bits.sidewalk]!
        }
        if w.bits.contains(.unpaved) { f *= 1.1 }
        return f
    }

    static func pace(_ kind: WayKind) -> Double { kind == .steps ? 0.6 : 1 }  // share of the walking speed

    /// Seconds spent at a node: waiting to cross.
    static func wait(_ b: NodeBits) -> Double {
        if b.contains(.signals) { return 20 }
        if b.contains(.crossing) { return b.contains(.marked) ? 8 : 15 }
        return 0
    }

    /// Seconds added for getting across a big road at `v`, from the edge `came` to the edge `going`, when the map shows nothing that
    /// stops its traffic. A walker would rather go some way to a signal.
    static func crossingPrice(_ g: WalkGraph, at v: Int32, came: Int32, going: Int32) -> Double {
        guard g.edgesAt(v).contains(where: { g.ways[Int(g.edges[Int($0)].way)].kind.isMajor }), !g.nodeBits[Int(v)].contains(.signals) else { return 0 }
        let a = g.points[Int(g.other(came, v))], b = g.points[Int(g.other(going, v))]
        guard let road = WalkRoute.streetCrossed(g, at: v, from: a, to: b), road.kind.isMajor else { return 0 }
        var marked = g.nodeBits[Int(v)].contains(.marked)
        for e in [came, going] {
            let w = g.ways[Int(g.edges[Int(e)].way)]
            guard w.kind == .crossing else { continue }
            if w.bits.contains(.signals) { return 0 }
            if w.bits.contains(.marked) { marked = true }
        }
        switch road.kind {
        case .trunk: return marked ? 90 : 900
        case .primary: return marked ? 40 : 360
        case .secondary: return marked ? 0 : 60
        default: return marked ? 0 : 20
        }
    }

    // MARK: search

    static func search(_ g: WalkGraph, from start: WalkPoint, to end: WalkPoint, options: WalkOptions) throws -> WalkRoute {
        let ss = g.snaps(start, reach_m: options.reach_m), es = g.snaps(end, reach_m: options.reach_m)
        if ss.isEmpty { throw WalkError.nothingNear(start: true) }
        if es.isEmpty { throw WalkError.nothingNear(start: false) }
        // The connected piece that is close to both ends.
        let shared = ss.keys.filter { es[$0] != nil }
        guard let c = shared.min(by: { ss[$0]!.distance_m + es[$0]!.distance_m < ss[$1]!.distance_m + es[$1]!.distance_m }) else { throw WalkError.noRoute }
        let s = ss[c]!, t = es[c]!

        let n = g.points.count
        var cost = [Double](repeating: .infinity, count: n), from = [Int32](repeating: -1, count: n), done = [Bool](repeating: false, count: n)
        var heap = Heap()
        func h(_ v: Int32) -> Double { metres(g.points[Int(v)], t.point) / options.speed_mps }  // no way is liked better than 1.0

        let se = g.edges[Int(s.edge)], te = g.edges[Int(t.edge)]
        let sw = g.ways[Int(se.way)], tw = g.ways[Int(te.way)]
        func seconds(_ w: WalkGraph.Way, _ m: Double) -> Double { m * dislike(w) / (options.speed_mps * pace(w.kind)) }
        for (v, share) in [(se.a, s.t), (se.b, 1 - s.t)] where !g.nodeBits[Int(v)].contains(.blocked) {
            cost[Int(v)] = seconds(sw, Double(se.length_m) * share)
            heap.push(cost[Int(v)] + h(v), v)
        }
        // Both ends on the same segment: walk straight along it.
        var best = s.edge == t.edge ? seconds(sw, Double(se.length_m) * abs(t.t - s.t)) : .infinity
        var last: Int32 = -1

        while let (f, v) = heap.pop() {
            if f >= best { break }
            if done[Int(v)] { continue }
            done[Int(v)] = true
            let came = from[Int(v)] >= 0 ? from[Int(v)] : s.edge
            if v == te.a || v == te.b {
                let over = came == t.edge ? 0 : crossingPrice(g, at: v, came: came, going: t.edge)
                let total = cost[Int(v)] + over + seconds(tw, Double(te.length_m) * (v == te.a ? t.t : 1 - t.t))
                if total < best { best = total; last = v }
            }
            for ei in g.edgesAt(v) {
                let e = g.edges[Int(ei)], o = g.other(ei, v)
                if done[Int(o)] || g.nodeBits[Int(o)].contains(.blocked) { continue }
                let over = came == ei ? 0 : crossingPrice(g, at: v, came: came, going: ei)
                let next = cost[Int(v)] + over + seconds(g.ways[Int(e.way)], Double(e.length_m)) + wait(g.nodeBits[Int(o)])
                if next < cost[Int(o)] {
                    cost[Int(o)] = next
                    from[Int(o)] = ei
                    heap.push(next + h(o), o)
                }
            }
        }
        guard best < .infinity else { throw WalkError.noRoute }

        var nodes: [Int32] = [], ways: [Int32] = []
        var v = last
        while v >= 0 {
            nodes.append(v)
            let ei = from[Int(v)]
            if ei < 0 { break }
            ways.append(g.edges[Int(ei)].way)
            v = g.other(ei, v)
        }
        nodes.reverse()
        ways.reverse()
        return WalkRoute.build(g, nodes: nodes, ways: ways, start: s, end: t, asked: (start, end), options: options)
    }

    struct Heap {
        private var a: [(Double, Int32)] = []
        mutating func push(_ k: Double, _ v: Int32) {
            a.append((k, v))
            var i = a.count - 1
            while i > 0 {
                let p = (i - 1) / 2
                if a[p].0 <= a[i].0 { break }
                a.swapAt(i, p)
                i = p
            }
        }
        mutating func pop() -> (Double, Int32)? {
            guard let top = a.first else { return nil }
            let last = a.removeLast()
            if !a.isEmpty {
                a[0] = last
                var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1
                    var m = i
                    if l < a.count && a[l].0 < a[m].0 { m = l }
                    if r < a.count && a[r].0 < a[m].0 { m = r }
                    if m == i { break }
                    a.swapAt(i, m)
                    i = m
                }
            }
            return top
        }
    }
}
