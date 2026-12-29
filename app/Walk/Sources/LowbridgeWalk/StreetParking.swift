import Foundation

/// Where a car might be left on the street near a place (docs/interfaces/parking.md). Pure logic on the walking tiles, which hold
/// every street with its class and name, and on the bundled table of what OpenStreetMap says about each street's kerbs.
///
/// Nothing here knows that a space is empty or that parking is allowed: it says where to look, and how much the map knows.

/// How much the map knows about parking on a street. Lower is surer.
public enum ParkingEvidence: Int, Comparable, Sendable {
    /// The map itself marks parking on this street.
    case marked
    /// Nothing marked, but a street of this kind (a home street) usually has room at the kerb.
    case likely
    /// Nothing marked, and streets of this kind often have meters or no-parking signs.
    case maybe

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Something the map says about a street's parking that the driver should hear about before counting on it.
public enum CurbNote: Int, CaseIterable, Sendable {
    case paid, timeLimit, permit, someTimes, oneSideOnly
}

/// One street with somewhere to look.
public struct StreetParkingOption: Identifiable, Equatable, Sendable {
    public var id: Int64            // the OSM way of the point to drive to
    public var name: String         // "" when the street has no name in the data
    public var evidence: ParkingEvidence
    public var notes: [CurbNote]
    public var spot: WalkPoint      // the point to drive to: the nearest usable stretch to the place
    public var distance_m: Double   // straight line from `spot` to the place
    public var lines: [[WalkPoint]] // the usable stretches, for the map
}

public struct StreetParkingResult: Equatable, Sendable {
    /// Best first.
    public var options: [StreetParkingOption]
    /// Stretches the map marks as no parking on both sides, so the map can show where not to look.
    public var barred: [[WalkPoint]]
    /// Whether there was street data around the place at all. False means nothing is claimed, not that there is no parking.
    public var hasData: Bool

    public init(options: [StreetParkingOption] = [], barred: [[WalkPoint]] = [], hasData: Bool = false) {
        self.options = options; self.barred = barred; self.hasData = hasData
    }
}

public enum StreetParking {
    /// As far as a walk back from the car is offered (about six minutes).
    public static let radius_m = 450.0
    public static let limit = 4
    /// No parking this near a stop sign or signal (30 ft), or a crossing or corner (20 ft): the common US rule.
    public static let signSetback_m = 9.0, cornerSetback_m = 6.0
    /// A kerb shorter than this between two corners holds no car.
    static let minRun_m = 7.0
    static let step_m = 3.0

    /// Loads the tiles around `place` and looks. Throws only when the tile source does.
    public static func find(near place: WalkPoint, source: WalkTileSource, curbs: CurbTable = .bundled,
                            radius_m: Double = radius_m, limit: Int = limit) async throws -> StreetParkingResult {
        var tiles: [WalkTile] = []
        for id in WalkRouter.tiles(place, place, margin_m: radius_m) {
            try Task.checkCancellation()
            if let d = try await source.tile(id) { tiles.append(try WalkTile(d)) }
        }
        return find(near: place, tiles: tiles, curbs: curbs, radius_m: radius_m, limit: limit)
    }

    public static func find(near place: WalkPoint, tiles: [WalkTile], curbs: CurbTable,
                            radius_m: Double = radius_m, limit: Int = limit) -> StreetParkingResult {
        guard !tiles.isEmpty else { return StreetParkingResult() }
        let graph = WalkGraph(tiles)

        // Everything within reach, with a margin so that a corner just outside still keeps its kerb clear.
        let dLat = (radius_m + 30) / 111_320, dLon = dLat / max(0.2, cos(place.lat * .pi / 180))
        func near(_ p: WalkPoint) -> Bool { abs(p.lat - place.lat) <= dLat && abs(p.lon - place.lon) <= dLon }
        let local = graph.edges.filter { near(graph.points[Int($0.a)]) || near(graph.points[Int($0.b)]) }

        // Corners: where three or more pieces of street meet. Driveways and parking lanes (`minor`) do not make one.
        var degree: [Int32: Int] = [:]
        for e in local where isRoad(graph.ways[Int(e.way)]) {
            degree[e.a, default: 0] += 1; degree[e.b, default: 0] += 1
        }
        var keepClear = Buckets()
        for (n, d) in degree {
            let bits = graph.nodeBits[Int(n)]
            if bits.contains(.stopSign) || bits.contains(.signals) { keepClear.add(graph.points[Int(n)], signSetback_m) }
            else if d >= 3 || bits.contains(.crossing) { keepClear.add(graph.points[Int(n)], cornerSetback_m) }
        }

        struct Piece { var way: Int32; var line: [WalkPoint]; var evidence: ParkingEvidence; var notes: Set<CurbNote> }
        var pieces: [Piece] = []
        var barred: [[WalkPoint]] = []
        var sawStreet = false
        for e in local {
            let w = graph.ways[Int(e.way)]
            guard isRoad(w) else { continue }
            sawStreet = true
            let a = graph.points[Int(e.a)], b = graph.points[Int(e.b)]
            let tags = curbs[w.id]
            if let tags, tags.left == .none, tags.right == .none {
                barred.append([a, b]); continue
            }
            guard let (evidence, notes) = judge(w, tags) else { continue }
            // Walk the piece in short steps and keep the runs that are clear of every corner and sign.
            let n = max(1, Int((Double(e.length_m) / step_m).rounded(.up)))
            var run: [WalkPoint] = []
            func close() {
                if let f = run.first, let l = run.last, run.count > 1 { pieces.append(Piece(way: e.way, line: [f, l], evidence: evidence, notes: notes)) }
                run = []
            }
            for i in 0...n {
                let t = Double(i) / Double(n)
                let p = WalkPoint(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t)
                if keepClear.covers(p) { close() } else { run.append(p) }
            }
            close()
        }

        // One answer per street: pieces of the same name are the same street to a driver. Unnamed ones stay apart.
        var streets: [String: [Piece]] = [:]
        for p in pieces {
            let w = graph.ways[Int(p.way)]
            streets[w.name.isEmpty ? "way \(w.id)" : w.name, default: []].append(p)
        }
        var options: [StreetParkingOption] = []
        for (_, all) in streets {
            // Too little kerb to hold a car is no kerb.
            guard all.reduce(0, { $0 + metres($1.line[0], $1.line[1]) }) >= minRun_m else { continue }
            let best = all.map(\.evidence).min()!
            var spot: (d: Double, point: WalkPoint, way: Int32)?
            for p in all where p.evidence == best && metres(p.line[0], p.line[1]) >= minRun_m {
                let q = project(place, p.line[0], p.line[1])
                if q.distance_m < spot?.d ?? .infinity { spot = (q.distance_m, q.point, p.way) }
            }
            guard let spot, spot.d <= radius_m else { continue }
            let w = graph.ways[Int(spot.way)]
            let notes = all.filter { $0.way == spot.way }.reduce(into: Set<CurbNote>()) { $0.formUnion($1.notes) }
            options.append(StreetParkingOption(id: w.id, name: w.name, evidence: best, notes: notes.sorted { $0.rawValue < $1.rawValue },
                                               spot: spot.point, distance_m: spot.d,
                                               lines: all.filter { $0.evidence == best }.map(\.line).sorted { ($0[0].lat, $0[0].lon) < ($1[0].lat, $1[0].lon) }))
        }
        options.sort { (score($0), $0.id) < (score($1), $1.id) }
        return StreetParkingResult(options: Array(options.prefix(limit)), barred: barred, hasData: sawStreet)
    }

    /// A car park further than this from every named street is not said to be by one.
    public static let byStreet_m = 80.0

    /// The named street closest to each point, or "" where none is close: what a car park with no name is told apart by.
    public static func streetNames(by points: [WalkPoint], source: WalkTileSource) async throws -> [String] {
        var tiles: [WalkTile] = []
        for id in Set(points.flatMap { WalkRouter.tiles($0, $0, margin_m: byStreet_m) }) {
            try Task.checkCancellation()
            if let d = try await source.tile(id) { tiles.append(try WalkTile(d)) }
        }
        return streetNames(by: points, tiles: tiles)
    }

    public static func streetNames(by points: [WalkPoint], tiles: [WalkTile]) -> [String] {
        var best = points.map { _ in (distance_m: byStreet_m, name: "") }
        for t in tiles {
            func at(_ n: Int32) -> WalkPoint { WalkPoint(lat: Double(t.lat[Int(n)]) / 1e6, lon: Double(t.lon[Int(n)]) / 1e6) }
            // Not a driveway or a lane of the car park itself, and not a road that only passes over or under.
            for w in t.ways where w.kind.isStreet && !w.name.isEmpty && w.bits.isDisjoint(with: [.minor, .bridge, .tunnel]) {
                for (i, j) in zip(w.nodes, w.nodes.dropFirst()) {
                    let a = at(i), b = at(j)
                    for k in points.indices {
                        let d = project(points[k], a, b).distance_m
                        if d < best[k].distance_m || (d == best[k].distance_m && w.name < best[k].name) { best[k] = (d, w.name) }
                    }
                }
            }
        }
        return best.map(\.name)
    }

    /// Nearer is better, and a surer street is worth a longer walk.
    static func score(_ o: StreetParkingOption) -> Double {
        o.distance_m + (o.evidence == .marked ? 0 : o.evidence == .likely ? 60 : 180)
    }

    /// A street a car drives along and might stop beside: not a footpath, not a driveway or a parking-lot lane.
    static func isRoad(_ w: WalkGraph.Way) -> Bool { w.kind.isStreet && !w.bits.contains(.minor) }

    /// How much is known about this street, or nil when there is no reason to send anyone to it.
    static func judge(_ w: WalkGraph.Way, _ tags: CurbTags?) -> (ParkingEvidence, Set<CurbNote>)? {
        if w.bits.contains(.bridge) || w.bits.contains(.tunnel) { return nil }
        var notes: Set<CurbNote> = []
        if let tags {
            if tags.paid { notes.insert(.paid) }
            if tags.timeLimit { notes.insert(.timeLimit) }
            if tags.permit { notes.insert(.permit) }
            if tags.someTimes { notes.insert(.someTimes) }
            if tags.left == .none || tags.right == .none { notes.insert(.oneSideOnly) }
            if tags.left == .parking || tags.right == .parking { return (.marked, notes) }
        }
        // Nothing marked: judge by the kind of street. Service roads, main roads and highways are never suggested on a guess.
        switch w.kind {
        case .residential, .livingStreet: return (w.bits.contains(.unpaved) ? .maybe : .likely, notes)
        case .unclassified, .tertiary: return (.maybe, notes)
        default: return nil
        }
    }

    /// The clear circles round corners and signs, in buckets so each step looks at only its neighbours.
    struct Buckets {
        private var cells: [Int64: [(WalkPoint, Double)]] = [:]
        private static func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(y))) }
        private static func cell(_ p: WalkPoint) -> (Int, Int) { (Int((p.lon / 0.0003).rounded(.down)), Int((p.lat / 0.0003).rounded(.down))) }
        mutating func add(_ p: WalkPoint, _ radius_m: Double) {
            let (x, y) = Self.cell(p)
            cells[Self.key(x, y), default: []].append((p, radius_m))
        }
        func covers(_ p: WalkPoint) -> Bool {
            let (x, y) = Self.cell(p)
            for dx in -1...1 {
                for dy in -1...1 where cells[Self.key(x + dx, y + dy)]?.contains(where: { metres($0.0, p) < $0.1 }) == true { return true }
            }
            return false
        }
    }
}
