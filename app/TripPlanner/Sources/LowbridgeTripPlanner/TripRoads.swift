// Where the solver's routes come from. A graph on the phone answers on its own; anywhere else in the US the roads are graph
// cells joined per request (docs/interfaces/graph_cells.md), and each answer comes with the engine over the joined graph.
import Foundation
import LowbridgeEngine

/// A route and the engine its `edge_ids` belong to (the along-route stop search needs both), or why there is none.
public enum TripAnswer {
    case route(Route, Engine)
    case none(code: String, message: String)

    public var route: Route? { if case .route(let r, _) = self { return r }; return nil }
}

/// Not thread safe: the solver asks from one queue, one request at a time.
public protocol TripRoads: AnyObject {
    func answer(_ req: RouteRequest) -> TripAnswer
}

extension Engine: TripRoads {
    public func answer(_ req: RouteRequest) -> TripAnswer {
        let r = route(req)
        if let route = r.route { return .route(route, self) }
        return .none(code: r.error?.code ?? "no_route", message: r.error?.message ?? "no route found")
    }
}

extension CellRouter {
    /// One solver request from graph cells: on the roads already loaded when they hold the answer, else fetching and joining.
    public func tripAnswer(_ req: RouteRequest, cancel: CancelToken? = nil) -> TripAnswer {
        do {
            if let a = try reroute(req, cancel: cancel), let route = a.response.route, let engine = lastEngine { return .route(route, engine) }
            let a = try self.route(req, cancel: cancel)
            if let route = a.response.route, let engine = lastEngine { return .route(route, engine) }
            return .none(code: a.response.error?.code ?? "no_route", message: a.response.error?.message ?? "no route found")
        } catch let e as RouteError {
            return .none(code: e.code, message: e.message)
        } catch is CellError {
            return .none(code: "cells_unreadable", message: "the road data for this trip could not be read")
        } catch {
            return .none(code: "offline", message: "the roads for this trip could not be downloaded; check the connection")
        }
    }
}

/// The installed region graph for trips inside it, graph cells for the rest (the same choice the route panel makes).
public final class RegionOrCellRoads: TripRoads {
    let region: Engine?, inRegion: ([EngineCoordinate]) -> Bool, cells: ((RouteRequest) -> TripAnswer)?
    /// Codes that say the region graph does not have the roads, not that there is no legal way.
    public static let beyondRegion: Set<String> = ["out_of_region", "no_road_nearby", "no_route"]

    public init(region: Engine?, inRegion: @escaping ([EngineCoordinate]) -> Bool, cells: ((RouteRequest) -> TripAnswer)?) {
        self.region = region; self.inRegion = inRegion; self.cells = cells
    }

    public func answer(_ req: RouteRequest) -> TripAnswer {
        guard let region, inRegion([req.origin] + (req.waypoints ?? []) + [req.destination]) else {
            return cells?(req) ?? region?.answer(req) ?? .none(code: "no_roads", message: "there is no road data for this trip")
        }
        let a = region.answer(req)
        if case .none(let code, _) = a, Self.beyondRegion.contains(code), let cells { return cells(req) }
        return a
    }
}
