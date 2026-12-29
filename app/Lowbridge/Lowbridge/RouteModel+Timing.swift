import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgeRegions
import LowbridgeTripPlanner

/// NAV-22 (US-31): depart-at, arrive-by and what the route-choice screen needs from the model. The state itself (`tripTime`,
/// `panelHeight`, `previewFits`, `timingNote`) lives in Routing.swift as stored properties; everything that acts on it is here.
extension RouteModel {
    /// The time the driver would leave: the chosen departure, else now.
    var departureDate: Date { DepartureOverride.shared.departure() ?? Date() }

    /// The arrival at the destination: the drive and 5 minutes at each stop (the solver's `dwellMin`), so it agrees with the trip sheet.
    func arrival(of r: Route) -> Date { departureDate.addingTimeInterval(r.duration_s + SolverConfig().dwellMin * 60 * Double(max((r.legs?.count ?? 1) - 1, 0))) }

    /// Called by `tripTime`'s didSet: the requests now carry the new time.
    func timingChanged() {
        DepartureOverride.shared.set(tripTime)
        timingNote = nil
    }

    /// Arrive-by: the first route was asked for with the previous duration as a guess; ask again at the departure that makes it end on time,
    /// until the departure and the route agree (3 requests at most). Returns the route to carry on with. Depart-at and now: unchanged.
    /// The decision and its writes to `DepartureOverride` are `ArriveByRefiner` (tested in app/TripPlanner); `gen` is the override's
    /// generation when this compute began, so a request replaced by a newer one (another deadline, a stop added) writes nothing (#372).
    func refineArriveBy(_ mine: Int, _ gen: Int, _ first: Route, _ o: CLLocationCoordinate2D, _ d: CLLocationCoordinate2D) async -> Route {
        guard case .arriveBy(let deadline) = tripTime, !navigating else { return first }
        let via = remainingStops(passed: 0)
        let stopS = SolverConfig().dwellMin * 60 * Double(via.count)
        let ov = DepartureOverride.shared
        let now = Date()
        var latest = first
        var usualPair: [Route]?  // a usual way keeps the fastest beside it
        let cancel = RouteService.Cancel()
        let outcome = await ArriveByRefiner.refine(override: ov, generation: gen, deadline: deadline, stops: via.count, firstDuration: first.duration_s, now: now,
                                                   isCurrent: { mine == self.seq }) { dep in
            let resp = await self.routeOnCurrent(o, d, via: via, traffic: nil, cancel: cancel)
            guard mine == self.seq, let r = resp?.route else { return nil }
            latest = r
            usualPair = r.usual != nil ? resp?.routes : nil
            return r.duration_s
        }
        switch outcome {
        case .superseded, .unsolved: return first
        case .guessRight(let departure):  // the guess was right: nothing more to ask
            timingNote = Self.arriveNote(arrival: deadline, departure: departure, duration: first.duration_s + stopS, now: now)
            return first
        case .solved(let res):
            timingNote = Self.arriveNote(arrival: deadline, departure: res.departure, duration: res.duration_s + stopS, now: now)
            print("ROUTE_ARRIVE_BY", "passes=\(res.passes) converged=\(res.converged) late_s=\(Int(res.late_s)) duration_s=\(Int(res.duration_s))")
            if latest.duration_s != first.duration_s || latest.distance_m != first.distance_m {
                routes = usualPair ?? [latest]; selected = 0
                setRoute(latest)
            }
            return latest
        }
    }

    static func arriveNote(arrival: Date, departure: Date, duration: Double, now: Date) -> String {
        let end = departure.addingTimeInterval(duration)
        if end.timeIntervalSince(arrival) > 120 {
            let late = Int((end.timeIntervalSince(arrival) / 60).rounded())
            return "Leaving now you arrive \(TripTiming.clock(end)), \(late) min after \(TripTiming.clock(arrival))."
        }
        return "Leave by \(TripTiming.clock(departure)) to arrive by \(TripTiming.clock(arrival))."
    }

    /// Facts for every route in `routes`, for tags and sentences. Cached: the highway share walks the route's edges.
    func choiceFacts() -> [RouteFacts] {
        let key = ChoiceCache.key(routes: routes, vehicle: vehicle, engine: engine)
        if ChoiceCache.key == key { return ChoiceCache.facts }
        let g = engine?.graph
        let withLimits = vehicle.kind != .car
        let facts = routes.map { r -> RouteFacts in
            var fit: VehicleFit?
            if withLimits {
                let limits = RoadWarnings.all(route: r, vehicle: vehicle.request, cameras: false).filter { $0.kind.isLimit && $0.emphasis != .avoided }
                if !limits.isEmpty { fit = limits.contains { $0.emphasis == .tight } ? .tight : .fits }
            }
            return RouteFacts.make(r, graph: g, vehicleFit: fit)
        }
        ChoiceCache.key = key; ChoiceCache.facts = facts
        return facts
    }

    /// Fits every route (the chosen one and the alternatives) in the part of the map the panel leaves free. Called when the set of
    /// routes changes or the panel changes height, never while navigating.
    func fitChoices() {
        guard !navigating, !routes.isEmpty else { return }
        var all: [CLLocationCoordinate2D] = []
        for r in routes {
            let c = r.geometry.coordinates
            let step = max(c.count / 400, 1)
            all += stride(from: 0, to: c.count, by: step).map { .init(latitude: c[$0][1], longitude: c[$0][0]) }
            if let l = c.last { all.append(.init(latitude: l[1], longitude: l[0])) }
        }
        camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: all, bottom: panelHeight > 0 ? panelHeight + 52 : nil)  // the safe area and the credits line above the sheet
    }

    /// The panel's measured height changed (it grows with tags and a sentence): refit once if it moved enough to cover the route.
    func panelHeightChanged(_ h: CGFloat) {
        guard abs(h - panelHeight) > 16 else { return }
        panelHeight = h
        if route != nil, !navigating { fitChoices() }
    }
}

private enum ChoiceCache {
    nonisolated(unsafe) static var key = ""
    nonisolated(unsafe) static var facts: [RouteFacts] = []
    static func key(routes: [Route], vehicle: VehicleProfile, engine: Engine?) -> String {
        "\(engine.map { ObjectIdentifier($0).hashValue } ?? 0)|\(vehicle.kind)|\(vehicle.request.map { "\($0.height_m ?? 0)\($0.weight_kg ?? 0)" } ?? "")|"
            + routes.map { "\($0.duration_s.rounded()):\($0.distance_m.rounded()):\($0.edge_ids?.count ?? 0)" }.joined(separator: ",")
    }
}
