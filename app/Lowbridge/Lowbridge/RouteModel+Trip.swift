import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeRegions
import Observation
import QuartzCore

/// The trip: stops, destination, the saved-trip request. Split out of Routing.swift (NAV-16); no behaviour change.
extension RouteModel {
    /// The stops still to drive after `passed` more were reached, each with its trip number (#121, #161): every request made while navigating uses this.
    func remainingStops(passed: Int) -> [Coordinate] {
        let rest = stops.dropFirst(passed)
        return zip(rest, StopNumbering.numbers(reached: stopsReached + passed, count: rest.count)).map { $0.waypoint(number: $1) }
    }

    func addStop(_ c: CLLocationCoordinate2D, name: String?) {
        stops.append(Stop(coord: c, name: name ?? "Dropped pin")); stopsChanged()
        if let name { PlacesStore.shared.addRecent(Place(name: name, coord: c)) }  // #123: a named stop is a recent too
    }

    /// LB-065 (Go on the voice plan card): the planned stops in the plan's order and the destination become the trip, routed once
    /// from the current position. `startNow` also starts guidance when the route is ready.
    func setTrip(destination d: CLLocationCoordinate2D, name: String, stops planned: [Stop], startNow: Bool) async {
        if navigating { stopNavigation() }
        start = nil; stops = planned; stopsReached = 0; addingStop = false
        destination = d; destinationName = name; nextPressIsStart = true; overlayVersion += 1
        await compute()
        if startNow, route != nil, error == nil, !navigating { startNavigation() }
    }

    /// NAV-14 (US-28): puts a saved trip back and starts guidance. `restoreRoute`: the saved route as it was (same edge ids, so the
    /// region graph must be the one it was planned on), else the trip is calculated again from the current position.
    func resumeTrip(_ t: SavedTrip, restoreRoute: Bool) async {
        if navigating { return }
        start = nil; addingStop = false; nextPressIsStart = true
        stops = t.stops.map { Stop(coord: .init(latitude: $0.lat, longitude: $0.lon), name: $0.name) }; stopsReached = t.stopsReached
        destination = .init(latitude: t.destLat, longitude: t.destLon); destinationName = t.destinationName
        if restoreRoute && cellEngine == nil {
            seq += 1; routes = [t.route]; selected = 0; error = nil; busy = false
            setRoute(t.route)
        } else { await compute() }
        if route != nil, error == nil, !navigating { startNavigation(); tracker?.seekOnFirstFix = true }  // the car is somewhere along the saved route
    }

    /// Stops already reached but not yet dropped from `stops` (that happens when the next route is accepted, `StopNumbering.commit`): they stay the first
    /// entries, so reordering or removing must not touch them or move another stop in front of them, or the next route would drop the wrong stop and send the
    /// driver back to one already made.
    private var reachedPrefix: Int { navigating ? min(StopNumbering.passed(route: route, step: progress?.step ?? 0), stops.count) : 0 }
    func moveStops(from: IndexSet, to: Int) {
        let p = reachedPrefix, movable = IndexSet(from.filter { $0 >= p })
        guard !movable.isEmpty else { return }
        stops.move(fromOffsets: movable, toOffset: max(to, p)); stopsChanged()
    }
    func removeStops(at: IndexSet) {
        let p = reachedPrefix, removable = IndexSet(at.filter { $0 >= p })
        guard !removable.isEmpty else { return }
        stops.remove(atOffsets: removable); stopsChanged()
    }

    func stopsChanged() {
        addingStop = false; overlayVersion += 1
        if destination != nil { Task { await compute() } }
    }

    func setDestination(_ c: CLLocationCoordinate2D, name: String?, credit: String? = nil) {
        if addingStop && destination != nil { return addStop(c, name: name) }
        destination = c; destinationName = name; destinationCredit = credit; nextPressIsStart = true; overlayVersion += 1
        Task { await compute() }
    }

    func reset() {
        start = nil; destination = nil; destinationName = nil; stops = []; stopsReached = 0; addingStop = false; nextPressIsStart = true; overlayVersion += 1; clearRoute()
    }

    func focus(_ m: Maneuver) {
        camera = CameraCommand(id: (camera?.id ?? 0) + 1, coords: [.init(latitude: m.location.lat, longitude: m.location.lon)])
    }

    /// NAV-5: whether the route on screen came from graph cells (else the installed region's graph answered).
    var usesCells: Bool { cellEngine != nil }

    /// NAV-5: the request for the route on screen, for "Save this trip" to route again with the cache recording.
    func savedTripRequest() -> RouteRequest? {
        guard let o = origin, let d = destination else { return nil }
        return service.request(o, d, vehicle: vehicle.request, options: avoid.request, heading: nil, via: remainingStops(passed: 0))
    }
}
