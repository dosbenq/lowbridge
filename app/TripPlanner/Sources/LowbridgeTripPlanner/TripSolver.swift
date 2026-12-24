// The trip solver (LB-064, docs/interfaces/trip_plan.md): TripRequest in, Plan out.
//
//  1. times: departure and deadline from the request and the injected clock (no Date() here);
//  2. names: origin, destination and named stops through PlaceResolver (fuzzy); categories and brands as destinations: the
//     fastest of the nearest few; "near_destination" stops: the nearest within `within_mi` of the destination;
//  3. "on_the_way" stops (category or brand): AlongRoute on the base route (origin, fixed stops, destination), on the stop's leg
//     when the order is given, within the safe share of the range for a fuel stop;
//  4. order: every order of up to 4 stops on a leg matrix (one engine route per ordered pair), fastest feasible total wins (fuel
//     stop within the safe share), ties to the spoken order; `order: given` keeps the spoken order;
//  5. the final route with the stops as waypoints (each leg departs at its own time, route.md #103);
//  6. checks: fuel range, arrive-by with a buffer; each conflict comes with at most two options, checked on the leg matrix.
import Foundation
import LowbridgeEngine
import LowbridgeSearch
import LowbridgeAlongRoute

public typealias EngineCoordinate = LowbridgeEngine.Coordinate

public struct SavedPlace: Codable, Equatable {
    public var name: String, lat: Double, lon: Double
    public init(name: String, lat: Double, lon: Double) { self.name = name; self.lat = lat; self.lon = lon }
}

/// A town the app's bundled place list knows by the words spoken.
public struct KnownTown: Equatable {
    public var name: String, state: String, lat: Double, lon: Double
    public init(name: String, state: String, lat: Double, lon: Double) { self.name = name; self.state = state; self.lat = lat; self.lon = lon }
}

/// What the app knows that the spoken request does not. Everything time-dependent comes from here, so a solve is reproducible.
public struct SolveContext {
    public var now: Date
    public var timeZone: TimeZone
    public var currentLocation: EngineCoordinate?
    /// Saved places by lowercase word ("home", "work").
    public var savedPlaces: [String: SavedPlace]
    /// Towns by lowercase query. A named town is that town wherever it is: the search data around the start would only offer a local
    /// street or shop with its name ("Memphis" from Nashville).
    public var towns: [String: KnownTown]
    /// The app's confirmed vehicle profile; when set it is used instead of the request's spoken vehicle.
    public var vehicle: Vehicle?
    /// Whether the app's profile agrees that the spoken truck or RV is an HGV (trip_request.md "vehicle").
    public var profileIsHGV: Bool
    /// Passed to route requests as options.cost_model (nil: the engine default).
    public var costModel: String?
    public init(now: Date, timeZone: TimeZone, currentLocation: EngineCoordinate?, savedPlaces: [String: SavedPlace] = [:],
                vehicle: Vehicle? = nil, profileIsHGV: Bool = false, costModel: String? = nil, towns: [String: KnownTown] = [:]) {
        self.now = now; self.timeZone = timeZone; self.currentLocation = currentLocation; self.savedPlaces = savedPlaces
        self.vehicle = vehicle; self.profileIsHGV = profileIsHGV; self.costModel = costModel
        self.towns = towns
    }
}

/// The solver's rules (trip_plan.md "Rules"). Defaults are the documented values.
public struct SolverConfig {
    /// A fuel stop must be reached within this share of the stated range; a trip without one must fit in it.
    public var fuelSafeShare = 0.8
    /// Minutes spent at each stop, counted in the arrival time.
    public var dwellMin = 5.0
    /// Arrive-by buffer: `bufferShare` of the driving time, at least `bufferMinMin`, at most `bufferMaxMin` minutes.
    public var bufferMinMin = 5.0, bufferShare = 0.1, bufferMaxMin = 15.0
    /// Along-route search: stops within this many added minutes; when none, the best within `wideDetourMin` is used with a conflict.
    public var maxDetourMin = 10.0, wideDetourMin = 30.0
    /// The arrive-by buffer in seconds for a drive of `driveS` seconds (shared with the trip screen's deadline check, `TripSchedule`).
    public func bufferS(driveS: Double) -> Double {
        min(max(driveS * bufferShare, bufferMinMin * 60), bufferMaxMin * 60).rounded(.up)
    }
    /// "near_destination" radius when the driver gave none, miles; when none is inside, the nearest within `nearDestinationMaxMi` is used with a conflict.
    public var nearDestinationMi = 2.0, nearDestinationMaxMi = 10.0
    /// A category or brand destination: route to this many of the nearest and take the fastest.
    public var destinationCandidates = 5
    public init() {}
}

/// Not thread safe (the search index is not): call from the queue that owns `index`.
public final class TripSolver {
    public let roads: TripRoads, index: SearchIndex, config: SolverConfig
    let resolver: PlaceResolver
    /// The index to search for stops along a route: `index` unless it only covers the ground around the start (streamed
    /// search data), then the caller loads the data along the route here.
    let indexAlong: ((Route) -> SearchIndex?)?
    static let metersPerMile = 1609.344

    public init(roads: TripRoads, index: SearchIndex, config: SolverConfig = SolverConfig(), indexAlong: ((Route) -> SearchIndex?)? = nil) {
        self.roads = roads; self.index = index; self.config = config; self.indexAlong = indexAlong
        resolver = PlaceResolver(index: index)
    }

    public convenience init(engine: Engine, index: SearchIndex, config: SolverConfig = SolverConfig()) {
        self.init(roads: engine, index: index, config: config)
    }

    /// Stops along `route`, on the graph the route belongs to.
    func along(_ route: Route, on engine: Engine) -> AlongRoute { AlongRoute(engine: engine, index: indexAlong?(route) ?? index) }

    // MARK: working state

    struct Point { var place: ResolvedPlace; var coord: EngineCoordinate { EngineCoordinate(lat: place.lat, lon: place.lon) } }
    struct StopPick {
        var requestIndex: Int; var stop: TripStop; var place: ResolvedPlace; var detour: Double?; var isFuel: Bool
        var alongM: Double? = nil   // on_the_way: metres along its search route to where the detour leaves it, plus the way off it
    }
    struct Leg { var distance_m: Double; var duration_s: Double }

    final class Run {
        var plan: Plan
        var routes = 0
        init(_ r: TripRequest) {
            plan = Plan(status: .ok, request: r, origin: nil, destination: nil, stops: [], legs: [], total: nil, day: r.day, depart: nil,
                        depart_iso: nil, arrive: nil, arrive_iso: nil, deadline: nil, fuel: nil, conflicts: [], notes: [], route_request: nil,
                        timing: PlanTiming())
        }
        func conflict(_ code: ConflictCode, _ msg: String, stop: Int? = nil, _ options: [PlanOption] = []) {
            plan.conflicts.append(PlanConflict(code: code, message: msg, stop_index: stop, options: Array(options.prefix(2))))
        }
    }

    // MARK: solve

    public func solve(_ request: TripRequest, context ctx: SolveContext) throws -> Plan {
        let t0 = DispatchTime.now().uptimeNanoseconds
        func ms(_ a: UInt64) -> Double { (Double(DispatchTime.now().uptimeNanoseconds - a) / 1e5).rounded() / 10 }
        let req = request.canonical
        let run = Run(req)
        func finish() -> Plan {
            run.plan.timing.total_ms = ms(t0); run.plan.timing.routes = run.routes
            if run.plan.status == .ok && !run.plan.conflicts.isEmpty { run.plan.status = .conflict }
            return run.plan
        }
        let errs = req.validate()
        if !errs.isEmpty { run.conflict(.invalid_request, errs.joined(separator: "; ")); run.plan.status = .needs_input; return finish() }

        // 1. times
        let clock = Clock(now: ctx.now, tz: ctx.timeZone)
        var depart = ctx.now
        var departChosen = false   // the driver gave a departure time (so "leave earlier" is an option)
        if let t = req.depart_at, let m = TripTime.minutes(t) {
            let d = clock.date(minutes: m, day: req.day)
            if d < ctx.now { run.plan.notes.append("\(t) has passed: leaving now") } else { depart = d; departChosen = true }
        } else if let m = req.depart_in_min { depart = ctx.now.addingTimeInterval(Double(m) * 60); departChosen = true }
        var deadline: Date?
        if let t = req.arrive_by, let m = TripTime.minutes(t) { deadline = clock.date(minutes: m, day: req.day) }
        else if let m = req.arrive_in_min { deadline = ctx.now.addingTimeInterval(Double(m) * 60) }
        // tomorrow, a deadline and no departure time: plan to leave as late as the deadline allows (set after routing)
        let backPlan = req.day == .tomorrow && !departChosen && deadline != nil
        if backPlan, let dl = deadline { depart = max(ctx.now, dl.addingTimeInterval(-3600)) }

        // 2. names
        let tr = DispatchTime.now().uptimeNanoseconds
        let here = ctx.currentLocation
        var origin: ResolvedPlace?
        if let o = req.origin {
            origin = try resolvePlace(o, focus: here, ctx: ctx, run: run, role: "origin")
        } else if let h = here {
            origin = ResolvedPlace(query: "current location", kind: .place, match: .current_location, name: "Current location", context: "",
                                   lat: h.lat, lon: h.lon, osm: nil, similarity: 1, category: nil)
        } else { run.conflict(.no_origin, "No current location and no start was named") }
        guard let originP = origin else { run.plan.status = .needs_input; return finish() }
        run.plan.origin = originP
        guard let destQ = req.destination else {
            run.conflict(.no_destination, "No destination was given"); run.plan.status = .needs_input; return finish()
        }
        let baseReq = routeRequest(req, ctx: ctx, from: Point(place: originP).coord, to: Point(place: originP).coord, depart: depart, clock: clock)
        let destination: ResolvedPlace?
        switch destQ.kind {
        case .place: destination = try resolvePlace(destQ, focus: Point(place: originP).coord, ctx: ctx, run: run, role: "destination")
        case .category, .brand: destination = try nearestFastest(destQ, from: originP, base: baseReq, run: run)
        }
        guard let destP = destination else { run.plan.status = .needs_input; return finish() }
        run.plan.destination = destP
        if destQ.kind != .place {
            run.plan.notes.append("\(destQ.query): \(destP.name), the fastest of the nearest \(config.destinationCandidates)")
        }
        run.plan.timing.resolve_ms = ms(tr)

        // 3. stops
        let ts = DispatchTime.now().uptimeNanoseconds
        let safeM = req.fuel_range_mi.map { $0 * config.fuelSafeShare * Self.metersPerMile }
        var fixed: [StopPick] = [], flexible: [(Int, TripStop)] = []
        for (i, s) in req.stops.enumerated() {
            let qualified = s.kind == .brand && s.where == .on_the_way && (PlaceResolver.words(s.query).dropFirst().contains("in"))
            if s.kind == .place || qualified {   // a named place, or a brand with its town ("Costco in Durham"): one fixed place
                let focus = Self.mid(Point(place: originP).coord, Point(place: destP).coord)
                if let p = try resolver.resolve(s.query, kind: s.kind, focus: LowbridgeSearch.Coordinate(lat: focus.lat, lon: focus.lon)) {
                    fixed.append(StopPick(requestIndex: i, stop: s, place: p, detour: nil, isFuel: false))
                } else {
                    if qualified { flexible.append((i, s)); continue }
                    run.conflict(.stop_not_found, "No place called \"\(s.query)\" was found", stop: i,
                                 [PlanOption(code: .drop_stop, message: "Plan without \(s.query)", edit: TripEdit(remove_stops: [i]))])
                }
            } else if s.where == .near_destination {
                if let p = try nearDestination(s, index: i, dest: destP, run: run) { fixed.append(p) }
            } else {
                flexible.append((i, s))
            }
        }
        var picks = fixed
        func leg(from: EngineCoordinate, to: EngineCoordinate, via: [EngineCoordinate]) -> (RouteRequest, (route: Route, engine: Engine)?) {
            var r = routeRequest(req, ctx: ctx, from: from, to: to, depart: depart, clock: clock)
            r.waypoints = via.isEmpty ? nil : via
            return (r, routed(r, run: run))
        }
        if !flexible.isEmpty && req.order == .given {
            // in the spoken order, each stop on the leg from the stop before it to the next fixed stop (or the destination)
            var prev = Point(place: originP).coord, driven = 0.0
            for (i, s) in req.stops.enumerated() {
                if let f = fixed.first(where: { $0.requestIndex == i }) {
                    driven += Self.straightM(prev, Point(place: f.place).coord) * 1.3; prev = Point(place: f.place).coord; continue
                }
                guard flexible.contains(where: { $0.0 == i }) else { continue }
                let next = fixed.filter { $0.requestIndex > i }.min { $0.requestIndex < $1.requestIndex }.map { Point(place: $0.place).coord } ?? Point(place: destP).coord
                let (r, found) = leg(from: prev, to: next, via: [])
                guard let found else { run.plan.status = .needs_input; return finish() }
                if let p = try onTheWay(s, index: i, route: found.route, on: found.engine, request: r, safeM: safeM.map { max($0 - driven, 0) }, run: run) {
                    picks.append(p); driven += (p.alongM ?? 0); prev = Point(place: p.place).coord
                }
            }
        } else if !flexible.isEmpty {
            // the base route: origin, the fixed stops in spoken order, destination; the ordering below decides where each stop goes
            let via = fixed.sorted { $0.requestIndex < $1.requestIndex }.map { Point(place: $0.place).coord }
            let (r, found) = leg(from: Point(place: originP).coord, to: Point(place: destP).coord, via: via)
            guard let base = found else { run.plan.status = .needs_input; return finish() }
            for (i, s) in flexible {
                if let p = try onTheWay(s, index: i, route: base.route, on: base.engine, request: r, safeM: safeM, run: run) { picks.append(p) }
            }
        }
        run.plan.timing.stops_ms = ms(ts)

        // 4. order
        let to = DispatchTime.now().uptimeNanoseconds
        let pts = [Point(place: originP)] + picks.map { Point(place: $0.place) } + [Point(place: destP)]
        let n = picks.count
        let spoken = picks.indices.sorted { picks[$0].requestIndex < picks[$1].requestIndex }
        // leg matrix, filled on demand (one engine route per ordered pair; the orders and the drop-a-stop options read it)
        var matrix: [Int: [Int: Leg?]] = [:]
        func leg(_ a: Int, _ b: Int) -> Leg? {
            if let l = matrix[a]?[b] { return l }
            var r = routeRequest(req, ctx: ctx, from: pts[a].coord, to: pts[b].coord, depart: depart, clock: clock)
            r.options?.alternatives = nil
            run.routes += 1
            let l = roads.answer(r).route.map { Leg(distance_m: $0.distance_m, duration_s: $0.duration_s) }
            matrix[a, default: [:]][b] = .some(l)
            return l
        }
        func cost(_ perm: [Int]) -> (s: Double, m: Double, fuelM: Double?)? {   // perm: indexes into picks
            var s = 0.0, m = 0.0, fuel: Double? = nil, at = 0
            for p in perm.map({ $0 + 1 }) + [n + 1] {
                guard let l = leg(at, p) else { return nil }
                s += l.duration_s; m += l.distance_m
                if p <= n, picks[p - 1].isFuel, fuel == nil { fuel = m }
                at = p
            }
            return (s, m, fuel)
        }
        var order = spoken
        var fuelBlocked = false
        if n >= 2 && req.order == .best {
            var best: (perm: [Int], s: Double)? = nil, bestAny: (perm: [Int], s: Double)? = nil
            for perm in Self.permutations(spoken) {
                guard let c = cost(perm) else { continue }
                if bestAny == nil || c.s < bestAny!.s - 1 { bestAny = (perm, c.s) }
                let ok = safeM == nil || c.fuelM == nil || c.fuelM! <= safeM!
                if ok && (best == nil || c.s < best!.s - 1) { best = (perm, c.s) }
            }
            if let b = best { order = b.perm } else if let b = bestAny { order = b.perm; fuelBlocked = true }
        }
        run.plan.timing.order_ms = ms(to)

        // 5. final route
        let tc = DispatchTime.now().uptimeNanoseconds
        let ordered = order.map { picks[$0] }
        var finalReq = routeRequest(req, ctx: ctx, from: Point(place: originP).coord, to: Point(place: destP).coord, depart: depart, clock: clock)
        finalReq.waypoints = ordered.isEmpty ? nil : ordered.enumerated().map { k, p in
            EngineCoordinate(lat: p.place.lat, lon: p.place.lon, name: p.place.name, number: k + 1)
        }
        let dwellS = config.dwellMin * 60 * Double(ordered.count)
        guard let first = routed(finalReq, run: run) else { run.plan.status = .needs_input; return finish() }
        var (route, routeEngine) = first
        if backPlan, let dl = deadline {
            let buffer = bufferS(driveS: route.duration_s)
            depart = max(ctx.now, dl.addingTimeInterval(-(route.duration_s + dwellS + buffer)))
            finalReq.departure_time = clock.iso(depart)
            guard let r2 = routed(finalReq, run: run) else { run.plan.status = .needs_input; return finish() }
            (route, routeEngine) = r2
            run.plan.notes.append("Leave by \(clock.hhmm(depart)) to arrive by \(req.arrive_by ?? clock.hhmm(dl)) with the buffer")
        }
        run.plan.route_request = finalReq

        // legs and times
        let legs = route.legs.map { $0.map { Leg(distance_m: $0.distance_m, duration_s: $0.duration_s) } } ?? [Leg(distance_m: route.distance_m, duration_s: route.duration_s)]
        let names = [originP.name] + ordered.map(\.place.name) + [destP.name]
        var t = depart, miles = 0.0
        var planned: [PlannedStop] = []
        for (k, l) in legs.enumerated() {
            if k > 0 { t = t.addingTimeInterval(config.dwellMin * 60) }
            let d0 = t
            t = t.addingTimeInterval(l.duration_s)
            miles += l.distance_m / Self.metersPerMile
            run.plan.legs.append(PlanLeg(from: names[k], to: names[k + 1], distance_m: l.distance_m.rounded(), duration_s: l.duration_s.rounded(),
                                         depart: clock.hhmm(d0), arrive: clock.hhmm(t)))
            if k < ordered.count {
                let p = ordered[k]
                planned.append(PlannedStop(request_index: p.requestIndex, place: p.place, where: p.stop.where, detour_min: p.detour,
                                           miles_from_origin: (miles * 10).rounded() / 10, is_fuel: p.isFuel))
            }
        }
        let arrival = t
        run.plan.stops = planned
        let chargers = planned.filter { $0.place.category == "ev_charging" }
        for c in chargers { run.plan.notes.append("\(c.place.name): \(ChargerInfo.line(c.place.osm.flatMap(ChargerDirectory.info)))") }
        if !chargers.isEmpty { run.plan.notes.append("The arrival time does not include charging. Check that the plug fits your car.") }
        run.plan.total = PlanTotal(distance_m: route.distance_m.rounded(), duration_s: route.duration_s.rounded(), dwell_s: dwellS,
                                   distance_mi: (route.distance_m / Self.metersPerMile * 10).rounded() / 10,
                                   minutes: Int(((route.duration_s + dwellS) / 60).rounded()))
        run.plan.depart = clock.hhmm(depart); run.plan.depart_iso = clock.iso(depart)
        run.plan.arrive = clock.hhmm(arrival); run.plan.arrive_iso = clock.iso(arrival)

        // 6. checks
        // drop-one-stop alternatives on the leg matrix (for the options)
        func withoutStop(_ k: Int) -> (s: Double, m: Double, fuelOK: Bool)? {   // k: index into picks
            let rest = order.filter { $0 != k }
            if rest.isEmpty {
                return nil   // needs the direct route; computed separately
            }
            if rest.count == 1 || req.order == .given || n < 2 {
                return cost(rest).map { ($0.s, $0.m, safeM == nil || $0.fuelM == nil || $0.fuelM! <= safeM!) }
            }
            var best: (s: Double, m: Double, fuelOK: Bool)? = nil
            for perm in Self.permutations(rest) { if let c = cost(perm), best == nil || c.s < best!.s - 1 { best = (c.s, c.m, safeM == nil || c.fuelM == nil || c.fuelM! <= safeM!) } }
            return best
        }
        func directLeg() -> Leg? {
            var r = routeRequest(req, ctx: ctx, from: Point(place: originP).coord, to: Point(place: destP).coord, depart: depart, clock: clock)
            r.options?.alternatives = nil
            run.routes += 1
            return roads.answer(r).route.map { Leg(distance_m: $0.distance_m, duration_s: $0.duration_s) }
        }

        // fuel
        if let range = req.fuel_range_mi, let safe = safeM {
            let tripMi = route.distance_m / Self.metersPerMile
            let fuelStop = planned.first(where: \.is_fuel)
            let electric = req.stops.contains { $0.kind == .category && $0.query == "ev_charging" }
            let energy = electric ? "ev_charging" : "fuel"
            var status: FuelStatus
            if let f = fuelStop {
                status = f.miles_from_origin * Self.metersPerMile <= safe + 1 ? .ok : .unreachable
            } else if req.stops.contains(where: { $0.kind == .category && Self.refuels($0.query) }) || fuelBlocked {
                status = .unreachable
            } else {
                status = route.distance_m <= safe ? .not_needed : .fuel_stop_needed
            }
            run.plan.fuel = PlanFuel(range_mi: range, safe_share: config.fuelSafeShare, safe_range_mi: (range * config.fuelSafeShare * 10).rounded() / 10,
                                     miles_to_fuel: fuelStop?.miles_from_origin, trip_mi: (tripMi * 10).rounded() / 10, status: status)
            let safeMi = String(format: "%g", (range * config.fuelSafeShare * 10).rounded() / 10)
            switch status {
            case .unreachable:
                var opts: [PlanOption] = []
                let fuelIdx = fuelStop?.request_index ?? req.stops.firstIndex { $0.kind == .category && $0.query == energy }
                if req.order == .given && req.stops.count > 1 && fuelIdx.map({ $0 > 0 }) == true {
                    opts.append(PlanOption(code: .fuel_first, message: "Let the planner order the stops so \(electric ? "charging" : "gas") comes first", edit: TripEdit(order: .best)))
                }
                // the gas station nearest by road, when it is nearer than the one in the plan
                if let near = try nearestFuelByRoad(energy, from: originP, base: baseReq, run: run),
                   near.miles < (fuelStop?.miles_from_origin ?? .infinity) - 0.05 {
                    let within = near.miles * Self.metersPerMile <= safe ? "within the safe limit" : near.miles <= range ? "beyond the safe limit, within the range" : "beyond the range"
                    opts.append(PlanOption(code: .use_stop, message: String(format: "Go to %@ first, %.1f mi by road (%@)", near.place.name, near.miles, within), candidate: near.place))
                }
                let idx = fuelStop?.request_index ?? req.stops.firstIndex { $0.kind == .category && $0.query == energy }
                let msg = fuelStop.map { String(format: "%@ is %.1f mi away by road; with %.0f mi of range the safe limit is %@ mi (%.0f%%)", $0.place.name, $0.miles_from_origin, range, safeMi, config.fuelSafeShare * 100) }
                    ?? "No \(electric ? "charger" : "gas station") within the safe \(safeMi) mi (\(Int(config.fuelSafeShare * 100))% of \(Int(range)) mi of range)"
                run.conflict(.fuel_unreachable, msg, stop: idx, opts)
            case .fuel_stop_needed:
                var opts = [PlanOption(code: .add_fuel_stop, message: "Add a gas stop on the way", edit: TripEdit(add_stops: [TripStop(kind: .category, query: "fuel")]))]
                if let c = try? along(route, on: routeEngine).stopsAlongRoute(route: route, query: .category("fuel"), n: 1, maxDetourMin: config.maxDetourMin, request: finalReq,
                                                      alongRangeM: 0...min(safe, route.distance_m)).stops.first {
                    opts[0].message = "Add a gas stop on the way: \(c.name), \(c.detourLabel)"
                    opts[0].candidate = ResolvedPlace(query: "fuel", kind: .category, match: .category, name: c.name, context: "", lat: c.lat, lon: c.lon,
                                                      osm: c.osm, similarity: 1, category: "fuel")
                }
                run.conflict(.range_short, String(format: "The trip is %.1f mi; with %g mi of range the safe limit is %@ mi", tripMi, range, safeMi), opts)
            default: break
            }
        }

        // deadline, in whole minutes of the times shown (arrival rounded to the minute)
        if let dlRaw = deadline {
            let dl = clock.minute(dlRaw), arr = clock.minute(arrival)
            let bufferMin = Int((bufferS(driveS: route.duration_s) / 60).rounded(.up))
            func mins(_ a: Date, _ b: Date) -> Int { Int((b.timeIntervalSince(a) / 60).rounded()) }
            let spare = mins(arr, dl)
            let status: DeadlineStatus = spare >= bufferMin ? .on_time : spare >= 0 ? .tight : .late
            let byStr = req.arrive_by ?? clock.hhmm(dl)
            run.plan.deadline = PlanDeadline(arrive_by: byStr, arrive_by_iso: clock.iso(dl), buffer_min: bufferMin, spare_min: spare, status: status)
            if dl <= depart {
                run.conflict(.deadline_passed, "\(byStr) is before the departure (\(clock.hhmm(depart)))",
                             [PlanOption(code: .new_deadline, message: "Plan without the deadline: arrive \(clock.hhmm(arr))",
                                         edit: TripEdit(clear: [req.arrive_by != nil ? .arrive_by : .arrive_in_min]), arrive: clock.hhmm(arr))])
            } else if status != .on_time {
                // drop the stop whose removal saves most (estimated on the leg matrix at the trip's departure)
                var bestDrop: (k: Int, s: Double)? = nil
                for k in order {
                    let s: Double? = order.count == 1 ? directLeg()?.duration_s : withoutStop(k).map(\.s)
                    if let s, bestDrop == nil || s < bestDrop!.s - 1 { bestDrop = (k, s) }
                }
                var dropOpt: PlanOption? = nil
                if let b = bestDrop {
                    let a2 = clock.minute(depart.addingTimeInterval(b.s + config.dwellMin * 60 * Double(order.count - 1)))
                    let sp = mins(a2, dl)
                    if mins(a2, arr) >= 1 {
                        let p = picks[b.k]
                        dropOpt = PlanOption(code: .drop_stop, message: "Skip \(p.place.name): arrive \(clock.hhmm(a2))\(sp >= bufferMin ? "" : sp >= 0 ? ", still tight" : ", still late")",
                                             edit: TripEdit(remove_stops: [p.requestIndex]), arrive: clock.hhmm(a2), spare_min: sp)
                    }
                }
                let need = bufferMin - spare                       // minutes to gain
                let earlier = (need + 4) / 5 * 5                   // rounded up to 5
                var timeOpt: PlanOption
                if departChosen || backPlan, depart.addingTimeInterval(-Double(earlier) * 60) >= ctx.now {
                    let nd = depart.addingTimeInterval(-Double(earlier) * 60), na = arr.addingTimeInterval(-Double(earlier) * 60)
                    timeOpt = PlanOption(code: .leave_earlier, message: "Leave \(earlier) min earlier, at \(clock.hhmm(nd))",
                                         edit: TripEdit(depart_at: clock.hhmm(nd)), arrive: clock.hhmm(na), spare_min: mins(na, dl))
                } else {
                    let nd = clock.roundUp5(arr.addingTimeInterval(Double(bufferMin) * 60))
                    let edit: TripEdit = req.arrive_in_min != nil
                        ? TripEdit(arrive_in_min: Int((nd.timeIntervalSince(ctx.now) / 60).rounded(.up)))
                        : TripEdit(arrive_by: clock.hhmm(nd))
                    timeOpt = PlanOption(code: .new_deadline, message: "Aim for \(clock.hhmm(nd)) instead: arrive \(clock.hhmm(arr)) with the \(bufferMin) min buffer",
                                         edit: edit, arrive: clock.hhmm(arr), spare_min: mins(arr, nd))
                }
                // a drop that makes the deadline with the buffer comes first
                let opts = dropOpt.map { ($0.spare_min ?? -1) >= bufferMin ? [$0, timeOpt] : [timeOpt, $0] } ?? [timeOpt]
                if status == .late {
                    run.conflict(.deadline_missed, "Arrive \(clock.hhmm(arr)), \(-spare) min after \(byStr)", opts)
                } else {
                    run.conflict(.deadline_tight, "Arrive \(clock.hhmm(arr)), only \(spare) min before \(byStr) (buffer \(bufferMin) min)", opts)
                }
            }
        }
        if req.vehicle != nil && ctx.vehicle == nil { run.plan.notes.append("Vehicle size from the request: confirm it before navigating") }
        run.plan.timing.check_ms = ms(tc)
        return finish()
    }

    // MARK: pieces

    /// The route for `r`, or nil with the reason on the plan.
    func routed(_ r: RouteRequest, run: Run) -> (route: Route, engine: Engine)? {
        run.routes += 1
        switch roads.answer(r) {
        case .route(let route, let engine): return (route, engine)
        case .none(_, let message): run.conflict(.no_route, "No route: \(message)"); return nil
        }
    }

    func bufferS(driveS: Double) -> Double { config.bufferS(driveS: driveS) }

    func routeRequest(_ req: TripRequest, ctx: SolveContext, from: EngineCoordinate, to: EngineCoordinate, depart: Date, clock: Clock) -> RouteRequest {
        var r = RouteRequest(origin: EngineCoordinate(lat: from.lat, lon: from.lon), destination: EngineCoordinate(lat: to.lat, lon: to.lon))
        r.departure_time = clock.iso(depart)
        let a = Set(req.avoid)
        r.options = RouteOptions(avoid_tolls: a.contains(.tolls) ? true : nil, avoid_highways: a.contains(.highways) ? true : nil,
                                 avoid_ferries: a.contains(.ferries) ? true : nil, cost_model: ctx.costModel)
        if let v = ctx.vehicle { r.vehicle = v }
        else if let v = req.vehicle {
            var e = Vehicle(height_m: v.height_ft.map { $0 * 0.3048 }, length_m: v.length_ft.map { $0 * 0.3048 }, weight_kg: v.weight_lb.map { $0 * 0.45359237 })
            if (v.type == .truck || v.type == .rv) && ctx.profileIsHGV { e.hgv = true }
            r.vehicle = e
        }
        return r
    }

    func resolvePlace(_ p: TripPlace, focus: EngineCoordinate?, ctx: SolveContext, run: Run, role: String) throws -> ResolvedPlace? {
        let key = p.query.lowercased().trimmingCharacters(in: .whitespaces)
        if let s = ctx.savedPlaces[key] {
            return ResolvedPlace(query: p.query, kind: p.kind, match: .saved, name: s.name, context: "", lat: s.lat, lon: s.lon, osm: nil, similarity: 1, category: nil)
        }
        if ["home", "work"].contains(key) {
            run.conflict(.saved_place_missing, "\"\(p.query)\" is not a saved place"); return nil
        }
        if p.kind == .place, let t = ctx.towns[key] {
            return ResolvedPlace(query: p.query, kind: p.kind, match: .exact, name: t.name, context: t.state, lat: t.lat, lon: t.lon, osm: nil, similarity: 1, category: nil)
        }
        if p.kind != .place {
            // a category or brand origin: the nearest one
            let f = focus.map { LowbridgeSearch.Coordinate(lat: $0.lat, lon: $0.lon) }
            if let r = try categoryOrBrand(p.query, kind: p.kind, focus: f, limit: 1).first {
                return place(r, query: p.query, kind: p.kind)
            }
        } else if let r = try resolver.resolve(p.query, kind: p.kind, focus: focus.map { LowbridgeSearch.Coordinate(lat: $0.lat, lon: $0.lon) }) {
            return r
        }
        run.conflict(.place_not_found, "No place called \"\(p.query)\" was found for the \(role)")
        return nil
    }

    func place(_ r: LowbridgeSearch.SearchResult, query: String, kind: PlaceKind) -> ResolvedPlace {
        ResolvedPlace(query: query, kind: kind, match: kind == .category ? .category : .brand, name: r.name, context: r.context,
                      lat: r.location.lat, lon: r.location.lon, osm: r.osm,
                      similarity: kind == .brand ? (Self.brandSimilarity(query, r) * 100).rounded() / 100 : 1, category: r.category)
    }

    static func brandSimilarity(_ brand: String, _ r: LowbridgeSearch.SearchResult) -> Double {
        max(PlaceResolver.similarity(query: brand, name: r.name), r.poi?.brand.map { PlaceResolver.similarity(query: brand, name: $0) } ?? 0)
    }

    /// Places of a category, or of a brand (name or brand tag like the words), nearest first.
    func categoryOrBrand(_ q: String, kind: PlaceKind, focus: LowbridgeSearch.Coordinate?, limit: Int) throws -> [LowbridgeSearch.SearchResult] {
        if kind == .category, StopCategories.category(id: q) != nil {
            return try index.search(SearchQuery(text: "", focus: focus, kinds: [.poi], limit: limit, category: q)).results.filter { $0.category == q }
        }
        let rs = try index.search(SearchQuery(text: q, focus: focus, kinds: [.poi], limit: 50)).results
            .filter { Self.brandSimilarity(q, $0) >= PlaceResolver.minSimilarity }
        return Array(rs.sorted { ($0.distanceM ?? 0, $0.id) < ($1.distanceM ?? 0, $1.id) }.prefix(limit))
    }

    /// "the nearest hospital", "the nearest Walgreens": the fastest to reach of the nearest few.
    func nearestFastest(_ p: TripPlace, from o: ResolvedPlace, base: RouteRequest, run: Run) throws -> ResolvedPlace? {
        let rs = try categoryOrBrand(p.query, kind: p.kind, focus: LowbridgeSearch.Coordinate(lat: o.lat, lon: o.lon), limit: config.destinationCandidates)
        var best: (r: LowbridgeSearch.SearchResult, s: Double)? = nil
        for r in rs {
            var q = base
            q.destination = EngineCoordinate(lat: r.location.lat, lon: r.location.lon)
            run.routes += 1
            if let rt = roads.answer(q).route, best == nil || rt.duration_s < best!.s - 1 { best = (r, rt.duration_s) }
        }
        guard let b = best ?? rs.first.map({ ($0, 0.0) }) else {
            run.conflict(.place_not_found, "No \(StopCategories.category(id: p.query)?.label.lowercased() ?? p.query) was found near the start"); return nil
        }
        return place(b.r, query: p.query, kind: p.kind)
    }

    func nearDestination(_ s: TripStop, index i: Int, dest: ResolvedPlace, run: Run) throws -> StopPick? {
        let radiusMi = s.within_mi ?? config.nearDestinationMi
        let label = StopCategories.category(id: s.query)?.label.lowercased() ?? s.query
        if s.kind == .category && StopCategories.category(id: s.query) == nil {
            run.conflict(.stop_not_found, "Unknown stop category \(s.query)", stop: i, [PlanOption(code: .drop_stop, message: "Plan without it", edit: TripEdit(remove_stops: [i]))])
            return nil
        }
        let rs = try categoryOrBrand(s.query, kind: s.kind == .place ? .brand : s.kind, focus: LowbridgeSearch.Coordinate(lat: dest.lat, lon: dest.lon), limit: 10)
        guard let r = rs.first(where: { ($0.distanceM ?? .infinity) <= config.nearDestinationMaxMi * Self.metersPerMile }) else {
            run.conflict(.stop_not_found, "No \(label) within \(Int(config.nearDestinationMaxMi)) mi of \(dest.name)", stop: i,
                         [PlanOption(code: .drop_stop, message: "Plan without the \(label)", edit: TripEdit(remove_stops: [i]))])
            return nil
        }
        var p = place(r, query: s.query, kind: s.kind == .place ? .brand : s.kind)
        p.category = r.category ?? (s.kind == .category ? s.query : nil)
        let mi = (r.distanceM ?? 0) / Self.metersPerMile
        if mi > radiusMi {
            run.conflict(.stop_too_far, String(format: "The nearest %@ to %@ is %@, %.1f mi away (asked: within %.1f mi)", label, dest.name, r.name, mi, radiusMi), stop: i,
                         [PlanOption(code: .drop_stop, message: "Plan without the \(label)", edit: TripEdit(remove_stops: [i]))])
        }
        return StopPick(requestIndex: i, stop: s, place: p, detour: nil, isFuel: Self.refuels(r.category) || r.poi?.amenity == "fuel" || r.poi?.amenity == "charging_station")
    }

    /// The best place for an "on_the_way" stop along `route`: fewest added minutes. Searched once with the wide limit
    /// (`wideDetourMin`, corridor up to 6 km); a best stop over `maxDetourMin` is used with a `stop_too_far` conflict.
    /// A fuel or charging stop must leave the route within `safeM`.
    func onTheWay(_ s: TripStop, index i: Int, route: Route, on engine: Engine, request: RouteRequest, safeM: Double?, run: Run) throws -> StopPick? {
        let isCat = s.kind == .category && StopCategories.category(id: s.query) != nil
        let words = PlaceResolver.core(PlaceResolver.words(s.query)).joined(separator: " ")
        let query: StopQuery = isCat ? .category(s.query) : .text(words)
        let label = isCat ? StopCategories.category(id: s.query)!.label.lowercased() : s.query
        let corridor = s.within_mi.map { min(max($0 * Self.metersPerMile, 200), 20_000) }
        let fuelCat = isCat && Self.refuels(s.query)
        let range: ClosedRange<Double>? = (fuelCat ? safeM : nil).map { 0...max(0, min($0, route.distance_m)) }
        func sim(_ st: AlongRouteStop) -> Double {
            isCat ? 1 : max(PlaceResolver.similarity(query: s.query, name: st.name), st.brand.map { PlaceResolver.similarity(query: s.query, name: $0) } ?? 0)
        }
        var found = try along(route, on: engine).stopsAlongRoute(route: route, query: query, n: fuelCat ? 30 : 10, maxDetourMin: config.wideDetourMin, request: request,
                                              alongRangeM: range, corridorM: corridor).stops.filter { sim($0) >= PlaceResolver.minSimilarity }
        if fuelCat, let safe = safeM, found.count > 1 {
            // The range limit above is where the detour leaves the route; the station itself can be farther along the side road. Take the
            // first station (best detour first) that the driver reaches within the safe share by road, when there is one (#186). A station
            // well inside the share (where the detour leaves the route plus twice the straight-line distance from it is under 60% of it)
            // is accepted without a route.
            func reachable(_ st: AlongRouteStop) -> Bool {
                if st.distance_along_route_m + 2 * st.distance_from_route_m <= 0.6 * safe { return true }
                // at the precision the plan reports (0.1 mi), the same as the check on the plan (`PlanFuel.status`)
                let mi = roadDistance(from: request.origin, to: EngineCoordinate(lat: st.lat, lon: st.lon), base: request, run: run) / Self.metersPerMile
                return (mi * 10).rounded() / 10 * Self.metersPerMile <= safe + 1
            }
            if let i = found.firstIndex(where: reachable) { found = [found[i]] }
        }
        guard let st = found.first else {
            if fuelCat && safeM != nil { return nil }   // reported by the fuel check (fuel_unreachable) with its options
            let where_ = s.within_mi.map { String(format: " within %.1f mi of the route", $0) } ?? ""
            run.conflict(.stop_not_found, "No \(label) found on the way\(where_)", stop: i,
                         [PlanOption(code: .drop_stop, message: "Plan without the \(label)", edit: TripEdit(remove_stops: [i]))])
            return nil
        }
        // the driver's own distance ("within 2 miles of the route") replaces the minutes limit
        // chosen by search cost (detour_min, avoid penalties included); judged and shown in clock minutes (detour_real_min, #179)
        if s.within_mi == nil && st.detour_real_min > config.maxDetourMin {
            run.conflict(.stop_too_far, "The best \(label) on the way, \(st.name), adds \(Int(st.detour_real_min.rounded())) min", stop: i,
                         [PlanOption(code: .drop_stop, message: "Plan without the \(label)", edit: TripEdit(remove_stops: [i]))])
        }
        let p = ResolvedPlace(query: s.query, kind: s.kind, match: isCat ? .category : .brand, name: st.name, context: "", lat: st.lat, lon: st.lon,
                              osm: st.osm, similarity: (sim(st) * 100).rounded() / 100, category: st.category)
        return StopPick(requestIndex: i, stop: s, place: p, detour: st.detour_real_min, isFuel: Self.refuels(st.category),
                        alongM: st.distance_along_route_m + st.distance_from_route_m)
    }

    /// The drive from `from` to `to` in metres (the request's options and vehicle, no waypoints); infinity without a route.
    func roadDistance(from: EngineCoordinate, to: EngineCoordinate, base: RouteRequest, run: Run) -> Double {
        var q = base
        q.origin = from; q.destination = to; q.waypoints = nil
        q.options?.alternatives = nil
        run.routes += 1
        return roads.answer(q).route?.distance_m ?? .infinity
    }

    struct NearFuel { var place: ResolvedPlace; var miles: Double }
    /// A stop that restores range: a gas station, or a charger for an electric car.
    static func refuels(_ category: String?) -> Bool { category == "fuel" || category == "ev_charging" }

    /// Of the `destinationCandidates` gas stations (or chargers) nearest to `o` in a straight line, the one with the shortest drive.
    func nearestFuelByRoad(_ category: String, from o: ResolvedPlace, base: RouteRequest, run: Run) throws -> NearFuel? {
        var best: (r: LowbridgeSearch.SearchResult, m: Double)? = nil
        for r in try categoryOrBrand(category, kind: .category, focus: LowbridgeSearch.Coordinate(lat: o.lat, lon: o.lon), limit: config.destinationCandidates) {
            var q = base
            q.destination = EngineCoordinate(lat: r.location.lat, lon: r.location.lon)
            run.routes += 1
            if let rt = roads.answer(q).route, best == nil || rt.distance_m < best!.m - 1 { best = (r, rt.distance_m) }
        }
        return best.map { NearFuel(place: place($0.r, query: "fuel", kind: .category), miles: ($0.m / Self.metersPerMile * 10).rounded() / 10) }
    }

    static func straightM(_ a: EngineCoordinate, _ b: EngineCoordinate) -> Double {
        let dy = (a.lat - b.lat) * 110_574, dx = (a.lon - b.lon) * 111_320 * cos(a.lat * .pi / 180)
        return (dx * dx + dy * dy).squareRoot()
    }

    static func mid(_ a: EngineCoordinate, _ b: EngineCoordinate) -> EngineCoordinate { EngineCoordinate(lat: (a.lat + b.lat) / 2, lon: (a.lon + b.lon) / 2) }

    /// Every order of `xs`, the given order first, then lexicographic by position.
    static func permutations(_ xs: [Int]) -> [[Int]] {
        if xs.count <= 1 { return [xs] }
        var out: [[Int]] = []
        for (i, x) in xs.enumerated() {
            var rest = xs; rest.remove(at: i)
            for p in permutations(rest) { out.append([x] + p) }
        }
        return out
    }
}

/// Local wall-clock arithmetic in the context's time zone.
struct Clock {
    let now: Date, tz: TimeZone
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c }
    func date(minutes m: Int, day: TripDay) -> Date {
        let start = cal.startOfDay(for: now)
        let d = cal.date(byAdding: .day, value: day == .tomorrow ? 1 : 0, to: start)!
        return cal.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: d)!
    }
    func hhmm(_ d: Date) -> String {
        let c = cal.dateComponents([.hour, .minute], from: minute(d))
        return String(format: "%02d:%02d", c.hour!, c.minute!)
    }
    func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter(); f.timeZone = tz; f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date(timeIntervalSince1970: d.timeIntervalSince1970.rounded()))
    }
    /// `d` rounded to the nearest whole minute.
    func minute(_ d: Date) -> Date { Date(timeIntervalSince1970: (d.timeIntervalSince1970 / 60).rounded() * 60) }
    func roundUp5(_ d: Date) -> Date {
        let c = cal.dateComponents([.minute, .second], from: d)
        let over = (c.minute! % 5) * 60 + c.second!
        return over == 0 ? d : d.addingTimeInterval(Double(300 - over))
    }
}
