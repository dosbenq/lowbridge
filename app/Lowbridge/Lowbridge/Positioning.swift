import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import QuartzCore

/// NAV-17 (US-24): positioning that survives bad GPS. `PositionKeeper` (app/Guidance, tested there) decides which fixes to believe and
/// how far a car that lost its fixes has gone; this is its clock and its wiring into `RouteModel`.
///
/// The timer is armed by each believed fix to fire `dropout_s` later, so while fixes come it never fires (no wakeups). After a dropout it
/// fires once a second, for at most `maxDeadReckon_s`, and moves the car along the route (or, in free drive, along the road it was
/// matched to) at the speed it had. A parked car, or one with no route or road under it, arms nothing.
@MainActor
final class Positioning {
    var keeper = PositionKeeper()
    /// The estimate is drawn and the speed limit and warnings follow it while this is true.
    private(set) var approximate = false
    /// Where the last estimate put the car, and the last believed fix (for dead reckoning along a route).
    var estimate: CLLocationCoordinate2D?
    private(set) var lastUsed: CLLocationCoordinate2D?
    /// Free drive: the road the last believed fix was matched to, and the matcher whose edge ids it is in.
    var lastRoad: (road: RoadMatch, matcher: MapMatcher)?
    /// Dead reckoning on a route starts from here (set at the first tick of a dropout).
    var base: (routeID: Int, along_m: Double)?
    private var path: (routeID: Int, line: PolylinePath)?
    private var timer: DispatchSourceTimer?
    var onTick: ((PositionKeeper.Advance) -> Void)?
    var onChange: (() -> Void)?
    /// For the results: timer firings that did dead reckoning, dropouts, fixes not believed.
    private(set) var ticks = 0, dropouts = 0, ignored = 0

    static var enabled: Bool { UserDefaults.standard.object(forKey: "positioningKeeper") == nil || UserDefaults.standard.bool(forKey: "positioningKeeper") }

    /// One real fix. True: believe it (it goes on to guidance). `active`: a route is driven or free drive is on.
    func take(_ loc: CLLocation, active: Bool) -> Bool {
        guard Self.enabled else { return true }
        let now = CACurrentMediaTime(), c = loc.coordinate
        let verdict = keeper.accept(lat: c.latitude, lon: c.longitude, speed_mps: loc.speed >= 0 ? loc.speed : nil, course_deg: loc.course >= 0 ? loc.course : nil,
                                    accuracy_m: loc.horizontalAccuracy, t: now, expected: approximate ? estimate.map { ($0.latitude, $0.longitude) } : nil)
        switch verdict {
        case .use:
            lastUsed = c; base = nil
            if approximate { approximate = false; estimate = nil; NSLog("POSITION recovered after %d dead-reckoning ticks", ticks); onChange?() }
            if active { arm(keeper.config.dropout_s) } else { timer?.cancel(); timer = nil }
            return true
        // Not driving: a rough fix (indoors, up to 500 m) still says where to plan from. Guidance and free drive keep the strict filter.
        case .ignore(.accuracy) where !active && loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 500:
            return true
        case .ignore(let why):
            ignored += 1
            if ignored % 20 == 1 { NSLog("POSITION fix ignored (%@), accuracy %.0f m", "\(why)", loc.horizontalAccuracy) }
            return false
        }
    }

    /// A route started or free drive ended: nothing to estimate any more.
    func stop() {
        timer?.cancel(); timer = nil
        if approximate { approximate = false; estimate = nil; onChange?() }
        keeper.reset(); lastRoad = nil; base = nil
    }

    func polyline(routeID: Int, line: [CLLocationCoordinate2D]) -> PolylinePath {
        if let p = path, p.routeID == routeID { return p.line }
        let p = PolylinePath(line.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) })
        path = (routeID, p)
        return p
    }

    private func arm(_ seconds: Double) {
        if timer == nil {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.fire() } }
            t.resume()
            timer = t
        }
        timer?.schedule(deadline: .now() + seconds, leeway: .milliseconds(100))
    }

    private func fire() {
        let was = keeper.state
        guard let a = keeper.tick(now: CACurrentMediaTime()) else {
            if keeper.state == .lost && was != .lost { NSLog("POSITION lost after %.0f s without a believed fix", keeper.config.maxDeadReckon_s); approximate = false; onChange?() }
            else if let l = keeper.last, keeper.state != .lost, l.speed >= keeper.config.minSpeed_mps { arm(0.5) }  // not yet 2.5 s since the last fix
            return
        }
        if !approximate { approximate = true; dropouts += 1; NSLog("POSITION dropout: dead reckoning at %.1f m/s", a.speed_mps); onChange?() }
        ticks += 1
        onTick?(a)
        arm(1)
    }
}

extension RouteModel {
    /// What the map draws apart from the system's location dot (ApproxPosition.swift).
    var positionMarker: PositionMarker? {
        if let a = approximatePosition { return PositionMarker(coordinate: a, approximate: true, follow: GPXDrive.shared.active, heading: heading) }
        if GPXDrive.shared.active, let h = here { return PositionMarker(coordinate: h, approximate: false, follow: true, heading: heading) }
        return nil
    }

    /// The dropout timer: the car is `a.distance_m` further along than the last believed fix. On a route that is along its line, in free drive
    /// along the matched road; the estimate goes through the same guidance as a fix.
    func deadReckon(_ a: PositionKeeper.Advance) {
        let pos = positioning
        var at: (c: CLLocationCoordinate2D, bearing: Double)?
        if navigating, progress?.awayPoint != nil { return }  // off the route: moving along it would be a guess
        if navigating, let r = route, !line.isEmpty, let last = pos.lastUsed {
            let p = pos.polyline(routeID: routeID, line: line)
            if pos.base?.routeID != routeID { pos.base = (routeID, p.along(GeoPoint(latitude: last.latitude, longitude: last.longitude))) }
            _ = r
            if let q = p.point(at: (pos.base?.along_m ?? 0) + a.distance_m) { at = (CLLocationCoordinate2D(latitude: q.point.latitude, longitude: q.point.longitude), q.bearing_deg) }
        } else if freeDrive, let l = pos.lastRoad, let q = l.matcher.advance(l.road, meters: a.distance_m) {
            at = (CLLocationCoordinate2D(latitude: q.lat, longitude: q.lon), q.bearing_deg)
        }
        guard let p = at else { return }
        pos.estimate = p.c
        approximatePosition = p.c
        handle(CLLocation(coordinate: p.c, altitude: 0, horizontalAccuracy: 40, verticalAccuracy: -1, course: p.bearing, speed: a.speed_mps, timestamp: Date()))
    }
}
