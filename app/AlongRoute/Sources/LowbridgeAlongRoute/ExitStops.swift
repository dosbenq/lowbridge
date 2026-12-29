// Stops at the next freeway exits (docs/interfaces/exit_stops.md): for each exit ahead, the gas, food and rest area reached from it.
//
// Exits come from the road graph (`Engine.highwayExits`), places from the search index around each exit, and one detour search
// (`Engine.detours`) says which of them are really reached by leaving at that exit, and what each adds. A place that is close as the
// crow flies but reached from another exit is listed there, or not at all.
import Foundation
import LowbridgeEngine
import LowbridgeSearch

public enum ExitPlaceKind: Int, CaseIterable, Equatable {
    case fuel, food, rest

    var categoryIds: [String] {
        switch self { case .fuel: return ["fuel"]; case .food: return ["restaurant", "coffee"]; case .rest: return ["rest_area"] }
    }
    public var label: String { switch self { case .fuel: return "Gas"; case .food: return "Food"; case .rest: return "Rest area" } }
    public var icon: String { switch self { case .fuel: return "fuelpump.fill"; case .food: return "fork.knife"; case .rest: return "toilet.fill" } }
}

/// One stop at an exit; `row` is what `addAlongStop` takes.
public struct ExitPlace: Equatable, Identifiable {
    public let kind: ExitPlaceKind
    public let row: AlongRow
    public var id: Int { row.id }
    /// "Shell", or the name; "Rest area" for a rest area that has nothing better.
    public var name: String { kind == .rest && row.stop.categoryLabel == nil ? "Rest area" : row.stop.name }
    public var accessibilityText: String { "\(kind.label): \(name), \(row.stop.on_route ? "on your route" : "adds \(row.minutesText.dropFirst())")" }
}

public struct ExitStops: Equatable, Identifiable {
    public let exit: HighwayExit
    /// At most one of each kind (the one that adds least), in `ExitPlaceKind` order.
    public let places: [ExitPlace]
    public var id: Int { Int(exit.along_m.rounded()) }

    public var title: String {
        if !exit.number.isEmpty { return "Exit \(exit.number)" }
        if exit.isServiceArea { return "Service area" }
        return places.contains { $0.kind == .rest } ? "Rest area" : "Exit with no number"
    }

    /// The list still worth showing with the car `doneM` along the route: an exit about to be passed is too late to take.
    public static func ahead(_ exits: [ExitStops], doneM: Double) -> [ExitStops] {
        exits.filter { $0.exit.along_m - doneM >= 300 }
    }
}

/// Driving time between two points of a route, from its steps (each maneuver's `distance_m` and `duration_s`).
public enum ExitTiming {
    /// Seconds from `fromM` to `toM` along the route; a step's time is spread evenly over its length.
    public static func seconds(_ steps: [(distance_m: Double, duration_s: Double)], fromM: Double, toM: Double) -> Double {
        var start = 0.0, total = 0.0
        for s in steps {
            let end = start + s.distance_m, lo = max(start, fromM), hi = min(end, toM)
            if hi > lo && s.distance_m > 0 { total += s.duration_s * (hi - lo) / s.distance_m }
            start = end
        }
        return total
    }
    /// "4 min", "1 h 5 min"; never under a minute.
    public static func text(seconds: Double) -> String {
        let m = max(1, Int((seconds / 60).rounded()))
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min"
    }
}

extension AlongRoute {
    /// How far ahead exits are listed, and how close an exit may be and still be offered (time to read, tap and move over).
    public static let exitWindowM = 30 * 1609.344, exitMinAheadM = 800.0
    /// How far around an exit's ramp places are looked for, the most they may add, and how many of each kind go to the detour search.
    static let exitRadiusM = 1500.0, exitMaxDetourMin = 8.0, perExitKind = 4
    /// A detour leaves "at" an exit when it leaves the route within this of the gore.
    static let exitMatchM = 150.0

    /// The stops at each freeway exit in the next `exitWindowM` after `fromM` metres of `route`, in driving order. Exits with nothing
    /// are left out. Empty when the route has no freeway there.
    public func exitStops(route: Route, fromM: Double, request: RouteRequest? = nil, cancel: CancelToken? = nil) throws -> [ExitStops] {
        let exits = engine.highwayExits(route: route, fromM: fromM + Self.exitMinAheadM, toM: fromM + Self.exitWindowM)
        guard !exits.isEmpty else { return [] }

        var places: [Int: (kind: ExitPlaceKind, place: LowbridgeSearch.SearchResult)] = [:]
        for x in exits {
            if cancel?.isCancelled == true { throw RouteError.cancelled }
            let r = Self.exitRadiusM, cosLat = cos(x.ramp.lat * .pi / 180)
            let dLat = r / 110_574, dLon = r / (111_320 * cosLat)
            for kind in ExitPlaceKind.allCases {
                var found: [(d: Double, p: LowbridgeSearch.SearchResult)] = []
                for id in kind.categoryIds {
                    var q = SearchQuery(text: "", kinds: [.poi], category: id)
                    q.bbox = [x.ramp.lon - dLon, x.ramp.lat - dLat, x.ramp.lon + dLon, x.ramp.lat + dLat]
                    for p in try index.places(matching: q).results {
                        let dx = (p.location.lon - x.ramp.lon) * 111_320 * cosLat, dy = (p.location.lat - x.ramp.lat) * 110_574
                        found.append(((dx * dx + dy * dy).squareRoot(), p))
                    }
                }
                found.sort { ($0.d, $0.p.id) < ($1.d, $1.p.id) }
                for f in found.prefix(Self.perExitKind) where places[f.p.id] == nil { places[f.p.id] = (kind, f.p) }
            }
        }

        // A signed service area or rest area with no place in the data still counts: its ramp is the stop.
        let candidates = places.values.sorted { $0.place.id < $1.place.id }
        let signed = exits.filter(\.isServiceArea)
        let points = candidates.map { LowbridgeEngine.Coordinate(lat: $0.place.location.lat, lon: $0.place.location.lon) } + signed.map(\.ramp)
        guard !points.isEmpty else { return [] }
        let end = min(route.distance_m, fromM + Self.exitWindowM + 3000)  // room to rejoin after the last exit
        let base = engine.routeJunctionM(route: route, atOrAfter: fromM)
        let detours = try engine.detours(route: route, points: points, request: request, maxDetourS: Self.exitMaxDetourMin * 60,
                                         alongRangeM: fromM...max(end, fromM), cancel: cancel)

        var best: [Int: [ExitPlaceKind: ExitPlace]] = [:]
        for (i, d) in detours.enumerated() {
            guard let d else { continue }
            let leave = base + d.leave_along_m, rejoin = base + d.rejoin_along_m
            let real = (d.detour_real_s / 6).rounded() / 10
            guard real <= Self.exitMaxDetourMin else { continue }
            let kind = i < candidates.count ? candidates[i].kind : .rest
            // Off the route: the detour leaves at the gore. On the route (the ramp the trip takes): the place follows the gore.
            let k = d.on_route
                ? exits.lastIndex { leave - $0.along_m >= -Self.exitMatchM && leave - $0.along_m <= Self.exitRadiusM }
                : exits.indices.filter { abs(exits[$0].along_m - leave) <= Self.exitMatchM }.min { abs(exits[$0].along_m - leave) < abs(exits[$1].along_m - leave) }
            guard let k else { continue }
            let x = exits[k]
            // A rest area is one you pull into from the freeway and drive on from, not a park toilet off a numbered exit.
            if kind == .rest && !(x.isServiceArea || x.number.isEmpty && (d.on_route || rejoin - leave <= 2500)) { continue }
            let stop: AlongRouteStop
            if i < candidates.count {
                let p = candidates[i].place, tags = p.poi
                let cat = kind.categoryIds.compactMap { StopCategories.category(id: $0) }.first {
                    $0.matches(amenity: tags?.amenity ?? "", shop: tags?.shop ?? "", cuisine: tags?.cuisine ?? "", tourism: tags?.tourism ?? "")
                } ?? StopCategories.category(id: kind.categoryIds[0])
                stop = AlongRouteStop(id: p.id, osm: p.osm, name: p.name, category: cat?.id, categoryLabel: cat?.label, brand: tags?.brand,
                                      lat: p.location.lat, lon: p.location.lon, detour_min: (d.detour_s / 6).rounded() / 10, detour_real_min: real,
                                      distance_along_route_m: d.leave_along_m.rounded(), rejoin_along_route_m: d.rejoin_along_m.rounded(),
                                      distance_from_route_m: 0, on_route: d.on_route)
            } else {
                let ramp = signed[i - candidates.count].ramp
                stop = AlongRouteStop(id: -(i + 1), osm: "", name: "Rest area", category: "rest_area", categoryLabel: nil, brand: nil,
                                      lat: ramp.lat, lon: ramp.lon, detour_min: (d.detour_s / 6).rounded() / 10, detour_real_min: real,
                                      distance_along_route_m: d.leave_along_m.rounded(), rejoin_along_route_m: d.rejoin_along_m.rounded(),
                                      distance_from_route_m: 0, on_route: d.on_route)
            }
            let place = ExitPlace(kind: kind, row: AlongRow(stop, side: .right, rangeStartM: base))
            if let old = best[k]?[kind] {
                // a named place beats the bare ramp; then the fewest added minutes
                if (place.row.stop.id < 0 ? 1 : 0, real, place.id) >= (old.row.stop.id < 0 ? 1 : 0, old.row.stop.detour_real_min, old.id) { continue }
            }
            best[k, default: [:]][kind] = place
        }
        return exits.indices.compactMap { k in
            guard let found = best[k] else { return nil }
            return ExitStops(exit: exits[k], places: ExitPlaceKind.allCases.compactMap { found[$0] })
        }
    }
}
