// Routing on the roads a cell route already loaded (NAV-2): alternatives, live traffic and traffic reroutes of a trip planned from cells.
// Nothing here fetches or joins a cell for `routeLoaded`: the engine of the last `route` answers, so edge ids stay those of the graph the shown
// route and the traffic overlay belong to. A route that would leave the loaded local cells is refused (roads and turn bans there are
// unknown), as `reroute` does; for alternatives such routes are dropped one by one and counted.
import Foundation

extension CellRouter {
    /// Alternatives need roads the best route's own cells do not have (the other way round a jam is on other roads). This joins the local cells
    /// of the last route with the `mid` cells (roads up to secondary) of the box around each leg and routes `req` on the result. Edge ids are those
    /// of the new graph, so the caller moves its guidance to that engine and then calls `commitWide`; until then `lastEngine` is the narrower graph,
    /// which the shown route still belongs to, and `routeLoaded(_, on:)` answers on either. nil: nothing was loaded before, or there is no route.
    public func routeWithAlternatives(_ req: RouteRequest, cancel: CancelToken? = nil) throws -> (response: RouteResponse, engine: Engine, stats: CellRouteStats)? {
        guard !routedLocal.isEmpty, store.index.levels["mid"] != nil else { return nil }
        let t0 = DispatchTime.now().uptimeNanoseconds
        let stops = [req.origin] + (req.waypoints ?? []) + [req.destination]
        // NAV-1: this join holds every road of every cell, so it keeps to the length the ordinary loop is allowed
        if let max = maxTripKm, crowKm(stops) > max { return try longAlternatives(req, stops, cancel: cancel) }
        var mid = Set<CellTile>()
        for (a, b) in zip(stops, stops.dropFirst()) { mid.formUnion(hwTiles("mid", a, b)) }
        let local = routedLocal
        store.resetCounters()
        try store.prefetch(local.sorted().map { ("local", $0) } + mid.sorted().map { ("mid", $0) }, cancel: cancel)
        var files: [CellFile] = []
        for t in local.sorted() { if let c = try store.cell("local", t.x, t.y) { files.append(c) } }
        for t in mid.sorted() { if let c = try store.cell("mid", t.x, t.y) { files.append(c) } }
        let (g, js) = try CellJoin.join(files, scratch: store.scratchDirectory)
        let engine = Engine(graph: g, intersectionParams: intersectionParams)
        engine.partlyLoaded = js.partlyLoaded
        let resp = engine.route(req, cancel: cancel)
        if resp.error?.code == "cancelled" { throw RouteError(code: "cancelled", message: "the request was cancelled") }
        guard resp.route != nil else { return nil }
        wideEngine = engine; wideGraph = g
        wideThinned = false
        var st = CellRouteStats()
        st.localCells = local.count; st.hwCells = mid.count; st.hwLevel = "mid"; st.nodes = js.nodes; st.edges = js.edges; st.joinSeconds = js.seconds
        st.fetchedBytes = store.fetchedBytes; st.fetchedFiles = store.fetchedFiles
        st.totalSeconds = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
        return (resp, engine, st)
    }

    /// The caller now follows `e` (from `routeWithAlternatives`): it becomes the loaded graph, and the narrower one is let go.
    @discardableResult public func commitWide(_ e: Engine) -> Bool {
        guard e === wideEngine else { return false }
        lastEngine = e; lastGraph = wideGraph
        if !wideThinned { routedFull = nil }  // the wide graph has every road of the loaded cells, also after a thinned one
        return true
    }

    /// The caller did not take the wider join (the trip changed or navigation began).
    public func discardWide() { if wideEngine !== lastEngine { wideEngine = nil; wideGraph = nil } }

    /// `req` on the loaded roads, with its own `options.alternatives` and `traffic`. `on`: the engine the caller's edge ids and overlay belong to; it
    /// must be the loaded graph or a wider join not yet committed, else nil (the overlay would be for another graph). The best route and every
    /// alternative lie in loaded local cells on the narrow graph (`dropped`: alternatives left out because they did not); on the wider graph they
    /// may also use `mid` roads. nil: no loaded roads, the points of `req` are not in loaded cells, there is no route, or the best route leaves them:
    /// call `route` then.
    public func routeLoaded(_ req: RouteRequest, on: Engine? = nil, cancel: CancelToken? = nil) throws -> (response: RouteResponse, engine: Engine, dropped: Int)? {
        if skeleton == nil || config.long == nil { try checkLength(req) }
        guard let engine = on ?? lastEngine, engine === lastEngine || engine === wideEngine, !routedLocal.isEmpty, let zl = store.index.levels["local"]?.zoom else { return nil }
        let wide = engine === wideEngine
        let points = ([req.origin] + (req.waypoints ?? []) + [req.destination]).map { (lat: $0.lat, lon: $0.lon) }
        if !wide, let full = routedFull { guard points.allSatisfy({ full.contains(lat: $0.lat, lon: $0.lon) }) else { return nil } }  // a thinned graph (NAV-1), as `reroute`
        else { guard tilesNear(points, zoom: zl, level: "local", config.end).isSubset(of: routedLocal) else { return nil } }
        var resp = engine.route(req, cancel: cancel)
        if resp.error?.code == "cancelled" { throw RouteError(code: "cancelled", message: "the request was cancelled") }
        guard let route = resp.route, wide || loaded(route, zl) else { return nil }
        var dropped = 0
        if let alts = resp.routes {
            let keep = alts.enumerated().filter { wide || $0.offset == 0 || loaded($0.element, zl) }.map(\.element)
            dropped = alts.count - keep.count
            resp.routes = keep
        }
        if wide && wideThinned { dropped += dropSlow(&resp) }
        return (resp, engine, dropped)
    }

    private func loaded(_ r: Route, _ zl: Int) -> Bool {
        for p in Self.densify(r.geometry.coordinates, step: 0.25) {
            if !routedLocal.contains(cellTile(lat: p.lat, lon: p.lon, zoom: zl)) || routedFull?.contains(lat: p.lat, lon: p.lon) == false { return false }
        }
        return true
    }
}
