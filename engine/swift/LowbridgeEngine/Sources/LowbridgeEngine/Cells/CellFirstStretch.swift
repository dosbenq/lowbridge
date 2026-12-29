// The first stretch of a long trip (NAV-1b): a coast-to-coast trip reads 157 MB of cells before its whole route is known, but which way to leave town is
// known from a handful of them. The highway skeleton gives the way as a whole and its time; the cells under its first tens of kilometres give real
// guidance from the start to a point on that way. The driver can set off on it while `route` plans the whole trip (docs/interfaces/graph_cells.md).
import Foundation

public struct FirstStretch {
    /// The route from the start to the hand-over point, on `engine`'s graph. Its last maneuver is not an arrival: see `isHandover`.
    public var response: RouteResponse
    public let engine: Engine
    /// From the hand-over point to the end of the trip, from the skeleton: seconds (a lower estimate, junctions and city streets are not counted in full) and
    /// kilometres in straight lines between junctions.
    public let restSeconds: Double, restKm: Double
    /// The rest of the way in straight lines between junctions, for drawing.
    public let rest: [Coordinate]
    public let stats: CellRouteStats
    public static let handoverText = "Keep going. The rest of the trip is still being planned."
}

/// How far the planning of a long trip is, for a progress line. Bytes are of the cells known to be needed so far; the total can grow a little.
public struct CellPlanProgress: Equatable {
    public var bytesRead: Int, bytesWanted: Int
}

extension CellRouter {
    /// nil when the trip is not one for it (no skeleton, first leg under `fromKm` in a straight line), or when a first stretch cannot be made sure of: plan
    /// the trip with `route` then. Leaves the loaded roads of the last route as they are; the cells it reads stay in the store for `route`.
    public func firstStretch(_ req: RouteRequest, km stretchKm: Double = 60, fromKm: Double = 150, cancel: CancelToken? = nil) throws -> FirstStretch? {
        let stops = [req.origin] + (req.waypoints ?? []) + [req.destination]
        guard let sk = skeleton, let long = config.long, let zl = store.index.levels["local"]?.zoom, crowKm([stops[0], stops[1]]) >= max(fromKm, long.fromKm) else { return nil }
        if let c = connectivity { for (a, b) in zip(stops, stops.dropFirst()) where !c.mayConnect(a, b, store.index) { return nil } }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let avoid = (tolls: req.options?.avoid_tolls ?? false, highways: req.options?.avoid_highways ?? false, ferries: req.options?.avoid_ferries ?? false)
        let floor = SearchFloor(intersectionParams, req)
        guard let trip = sk.trip(stops[0], stops[1], avoid: avoid, floor: floor, reachKm: long.reachKm, ordinary: long.ordinaryHighway) else { return nil }
        // the junction of the way that is `stretchKm` down the road, and which way the road runs there
        let way = trip.nodes.map { sk.point($0) }
        guard way.count > 3 else { return nil }
        var km = CellSkeleton.km((stops[0].lat, stops[0].lon), way[0]), at = 0
        while at < way.count - 2 && km < stretchKm { at += 1; km += CellSkeleton.km(way[at - 1], way[at]) }
        trace?("first stretch: junction \(at) of \(way.count), \(Int(km)) km, starts \(way[0])")
        guard at > 0, at < way.count - 2 else { return nil }
        // the cells at the start and under the way to it, and no others: every one of them is needed for the whole trip too
        var local = tilesNear([(stops[0].lat, stops[0].lon)], zoom: zl, level: "local", .km(2))
        let line = Self.densify(([(lat: stops[0].lat, lon: stops[0].lon)] + way[0...(at + 1)]).map { [$0.lon, $0.lat] }, step: 1)
        for p in line { local.insert(cellTile(lat: p.lat, lon: p.lon, zoom: zl)) }
        local = local.filter { exists("local", $0) }
        store.resetCounters()
        var tried = 0
        for round in 1...6 {
            if cancel?.isCancelled == true { throw RouteError(code: "cancelled", message: "the request was cancelled") }
            let (g, js) = try CellJoin.join(try store.cells(local.sorted().map { ("local", $0) }, cancel: cancel), scratch: store.scratchDirectory)
            let engine = Engine(graph: g, intersectionParams: intersectionParams)
            engine.partlyLoaded = js.partlyLoaded
            /// This junction does not do (a ramp, a bend, a bridge above the road): the next one down the way.
            func next(_ why: String) -> Bool {
                trace?("first stretch: \(why) at junction \(at), \(Int(km)) km")
                tried += 1
                guard tried < 5, at < way.count - 3 else { return false }
                at += 1; km += CellSkeleton.km(way[at - 1], way[at])
                for p in Self.densify([way[at - 1], way[at], way[at + 1]].map { [$0.lon, $0.lat] }, step: 1) { local.insert(cellTile(lat: p.lat, lon: p.lon, zoom: zl)) }
                local = local.filter { exists("local", $0) }
                return true
            }
            let toward = bearing(way[at], way[at + 1])
            // The skeleton's point lies between the two carriageways of a motorway: go to the middle of the nearest main road that runs the right way.
            var best: (d: Double, p: (lat: Double, lon: Double))?
            for e in engine.snapIndex.near(way[at]) where g.roadClass(e) <= 2 && g.flags(e) & (EdgeFlag.link | EdgeFlag.ferry) == 0 {
                let s = g.shape(e), turn = abs((bearing(s[0], s[s.count - 1]) - toward + 540).truncatingRemainder(dividingBy: 360) - 180)
                guard turn <= 50, let c = cut(s, 0.5, 0.5).first else { continue }
                let d = CellSkeleton.km(way[at], c)
                if d < best?.d ?? 1.5 { best = (d, c) }
            }
            guard let to = best?.p else { if next("no main road the right way") { continue }; return nil }
            var ask = req
            ask.waypoints = nil; ask.traffic = nil; ask.options?.alternatives = nil; ask.options?.arrive_curb_side = nil  // its end is a handover point, not a place
            ask.destination = Coordinate(lat: to.lat, lon: to.lon)
            var resp = engine.route(ask, cancel: cancel)
            if resp.error?.code == "cancelled" { throw RouteError(code: "cancelled", message: "the request was cancelled") }
            guard var r = resp.route else { if next(resp.error?.code ?? "no route") { continue }; return nil }
            // it must lie in cells that were read, and be about as long as the way says: a detour means something is missing here
            let under = Set(Self.densify(r.geometry.coordinates, step: 0.25).map { cellTile(lat: $0.lat, lon: $0.lon, zoom: zl) }).filter { exists("local", $0) }
            if !under.isSubset(of: local) { trace?("first stretch: round \(round) left the cells it had, \(under.subtracting(local).count) more"); local.formUnion(under); continue }
            guard r.distance_m / 1000 <= 1.4 * km + 5 else { if next("\(Int(r.distance_m / 1000)) km") { continue }; return nil }
            r.maneuvers[r.maneuvers.count - 1].instruction = FirstStretch.handoverText
            resp.route = r; resp.routes = nil
            var restKm = 0.0
            for (a, b) in zip(way[at...], way[(at + 1)...]) { restKm += CellSkeleton.km(a, b) }
            var rest = way[at...].map { Coordinate(lat: $0.lat, lon: $0.lon) }, seconds = Double(trip.to[trip.nodes[at]]) / 10
            for (a, b) in zip(stops.dropFirst(), stops.dropFirst(2)) {
                guard let t = sk.trip(a, b, avoid: avoid, floor: floor, reachKm: long.reachKm, ordinary: long.ordinaryHighway) else { return nil }
                seconds += t.seconds; rest += t.path.map { Coordinate(lat: $0.lat, lon: $0.lon) }
                for (p, q) in zip(t.path, t.path.dropFirst()) { restKm += CellSkeleton.km(p, q) }
            }
            var st = CellRouteStats()
            st.iterations = round; st.localCells = local.count; st.nodes = js.nodes; st.edges = js.edges
            st.fetchedBytes = store.fetchedBytes; st.fetchedFiles = store.fetchedFiles; st.fetchSeconds = store.fetchSeconds; st.decodeSeconds = store.decodeSeconds
            st.joinSeconds = js.seconds; st.totalSeconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
            return FirstStretch(response: resp, engine: engine, restSeconds: seconds, restKm: restKm, rest: rest, stats: st)
        }
        return nil
    }
}
