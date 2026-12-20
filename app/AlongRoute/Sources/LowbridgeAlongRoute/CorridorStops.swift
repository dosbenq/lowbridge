// Corridor stops by category (PL-6, docs/interfaces/corridor_stops.md): the stops of a kind within a corridor of a route, in driving
// order, each with where it is along the route and its detour. One implementation shared with search-along-route: this is
// `AlongRoute.stopsAlongRoute` (same candidates, same detour search) asked for a category group and listed by distance along.
import Foundation
import LowbridgeEngine
import LowbridgeSearch

/// A trip-planner kind of stop ("food", "lodging") and the stop categories (`StopCategories`) it covers.
public struct CorridorGroup: Equatable {
    public let id: String, label: String, categoryIds: [String]

    public static let all: [CorridorGroup] = [
        CorridorGroup(id: "fuel", label: "Fuel", categoryIds: ["fuel"]),
        CorridorGroup(id: "ev_charging", label: "EV charging", categoryIds: ["ev_charging"]),
        CorridorGroup(id: "food", label: "Food", categoryIds: ["restaurant", "coffee"]),
        CorridorGroup(id: "lodging", label: "Lodging", categoryIds: ["hotel"]),
        CorridorGroup(id: "rest", label: "Rest stop", categoryIds: ["restroom", "rest_area"]),
        CorridorGroup(id: "attraction", label: "Attractions", categoryIds: ["attraction"]),
    ]

    /// A group id ("food"), else a single stop category id ("pharmacy") or phrase ("gas station", "rest stop"); nil when unknown.
    public static func resolve(_ name: String) -> CorridorGroup? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        if let g = all.first(where: { $0.id == key }) { return g }
        guard let c = StopCategories.category(id: key) ?? StopCategories.resolve(name) else { return nil }
        if let g = all.first(where: { $0.categoryIds.count == 1 && $0.categoryIds[0] == c.id }) { return g }
        return CorridorGroup(id: c.id, label: c.label, categoryIds: [c.id])
    }
}

extension AlongRoute {
    /// Up to `n` stops of `category` (a `CorridorGroup` id, a stop category id or phrase) within `maxDetourMin` of `route`, the best by
    /// detour, **listed in driving order** (`distance_along_route_m`, then detour). For a group of several categories ("food") each is
    /// searched and the places merged (one place once, the first category that has it). Args as `stopsAlongRoute`.
    /// - Throws: `SearchError.invalidQuery` for an unknown category or `n` / `maxDetourMin` out of range; `RouteError` as `stopsAlongRoute`.
    public func corridorStops(route: Route, category: String, n: Int = 10, maxDetourMin: Double = 10, request: RouteRequest? = nil,
                              alongRangeM: ClosedRange<Double>? = nil, corridorM: Double? = nil, cancel: CancelToken? = nil) throws -> AlongRouteResult {
        guard let group = CorridorGroup.resolve(category) else { throw SearchError.invalidQuery("unknown category \(category)") }
        var merged: AlongRouteResult?
        var seen = Set<Int>()
        for id in group.categoryIds {
            let r = try stopsAlongRoute(route: route, query: .category(id), n: n, maxDetourMin: maxDetourMin, request: request,
                                        alongRangeM: alongRangeM, corridorM: corridorM, cancel: cancel, order: .alongRoute)
            guard var m = merged else { merged = r; seen = Set(r.stops.map(\.id)); continue }
            let fresh = r.stops.filter { seen.insert($0.id).inserted }
            m.stops += fresh
            m.candidates += r.candidates; m.reachable += r.reachable
            m.timing.candidatesMs += r.timing.candidatesMs; m.timing.detoursMs += r.timing.detoursMs; m.timing.totalMs += r.timing.totalMs
            merged = m
        }
        guard var out = merged else { throw SearchError.invalidQuery("empty category group \(category)") }
        if group.categoryIds.count > 1 {
            out.stops.sort { ($0.detour_min, $0.distance_along_route_m, $0.id) < ($1.detour_min, $1.distance_along_route_m, $1.id) }
            out.stops = Array(out.stops.prefix(n))
            out.stops.sort { ($0.distance_along_route_m, $0.detour_min, $0.id) < ($1.distance_along_route_m, $1.detour_min, $1.id) }
        }
        return out
    }
}
