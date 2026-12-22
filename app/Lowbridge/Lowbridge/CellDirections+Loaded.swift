import Foundation
import LowbridgeEngine

/// NAV-2: asks on the roads the last cell route loaded (no fetch, no join), so alternatives and traffic routes of a cell trip use the
/// graph the shown route, the map matcher and the traffic overlay belong to. nil: the roads are not loaded far enough for this request.
extension CellDirections {
    func routeLoaded(_ req: RouteRequest, on engine: Engine?, cancel: CancelToken?) async -> (RouteResponse, Engine, dropped: Int)? {
        await run { [self] in
            guard let r = router, cancel?.isCancelled != true, let a = try? r.routeLoaded(req, on: engine, cancel: cancel) else { return nil }
            NSLog("CELL_LOADED %d alternatives (%d left out: outside the loaded cells), traffic %@", (a.response.routes?.count ?? 1) - 1, a.dropped, a.response.meta.traffic ?? "none")
            return (a.response, a.engine, a.dropped)
        }
    }

    /// Alternatives for the trip just routed: the wider join (`CellRouter.routeWithAlternatives`). The engine it returns replaces the one
    /// the shown route belongs to, so the caller adopts it and asks again for traffic (an overlay's edge ids belong to one graph).
    func alternatives(_ req: RouteRequest, cancel: CancelToken?) async -> (RouteResponse, Engine)? {
        await run { [self] in
            let t0 = CFAbsoluteTimeGetCurrent()
            guard let r = router, cancel?.isCancelled != true, let a = try? r.routeWithAlternatives(req, cancel: cancel) else { return nil }
            NSLog("CELL_ALTS %d alternatives, %d local + %d mid cells, %d edges, join %.1f s, %.1f s in all", (a.response.routes?.count ?? 1) - 1, a.stats.localCells, a.stats.hwCells,
                  a.stats.edges, a.stats.joinSeconds, CFAbsoluteTimeGetCurrent() - t0)
            return (a.response, a.engine)
        }
    }

    /// The app follows `wide` now: it becomes the loaded graph. `discardWide` when it did not take it.
    func commitWide(_ wide: Engine) async { await run { [self] in _ = router?.commitWide(wide) } }
    func discardWide() async { await run { [self] in router?.discardWide() } }
}
