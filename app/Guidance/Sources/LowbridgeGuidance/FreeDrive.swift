import Foundation
import LowbridgeEngine

/// When free drive (LB-046) is on. Free drive is the horizon without a route: the speed limit, warnings and curve alerts for the
/// road ahead, read from the most probable path. Pure logic on plain values and a clock the caller passes (seconds), so
/// `swift test` covers it; the app only feeds it fixes and a timer.
///
/// Starts by itself when the car holds `startSpeed_mps` for `startAfter_s`, or by the button (`start`). Ends when a route starts,
/// when the driver ends it, or when the car has not moved (`stopSpeed_mps`) for `stopAfter_s`: a red light does not end it, and
/// the stop is judged on the clock, not on fixes (a parked iPhone may stop sending them). After an End while moving it does not
/// start again until the car has slowed to a stop.
public struct FreeDriveTrigger: Equatable {
    public var startSpeed_mps = 5.0, startAfter_s = 4.0, stopSpeed_mps = 1.0, stopAfter_s = 180.0
    public private(set) var active = false
    public private(set) var manual = false  // started by the button
    private var movingSince: Double?, lastMoving = 0.0, suppressed = false

    public init() {}

    /// One call per fix. `speed_mps`: nil or negative is unknown (CoreLocation says -1): it counts as neither moving nor stopped.
    /// `routeActive`: a route is being driven; free drive gives way to it. Returns whether free drive is on.
    @discardableResult public mutating func update(speed_mps: Double?, now: Double, routeActive: Bool) -> Bool {
        if routeActive { reset(); return false }
        if let v = speed_mps, v >= 0 {
            if v < stopSpeed_mps { suppressed = false } else { lastMoving = now }
            if v >= startSpeed_mps { movingSince = movingSince ?? now } else { movingSince = nil }
            if !active, !suppressed, let m = movingSince, now - m >= startAfter_s { active = true; manual = false; lastMoving = now }
        }
        return tick(now: now)
    }

    /// The clock, without a fix: ends free drive after `stopAfter_s` of not moving.
    @discardableResult public mutating func tick(now: Double) -> Bool {
        if active, now - lastMoving >= stopAfter_s { end() }
        return active
    }

    /// The button. A parked car gets `stopAfter_s` to start moving.
    public mutating func start(now: Double) { active = true; manual = true; suppressed = false; lastMoving = now }

    /// The button, or the end of it: not started again by the car moving on until it has stopped once.
    public mutating func end() { active = false; manual = false; movingSince = nil; suppressed = true }

    /// A route started: everything starts over, and the car moving on starts free drive again after the route.
    private mutating func reset() { active = false; manual = false; movingSince = nil; suppressed = false }
}

/// What free drive shows and says: the horizon's `AheadState` (limit, features, vehicle limit, curve) as `RoadWarning`s,
/// so the chip, its signs and the spoken alerts are the ones the route uses (`RoadWarnings`, `RoadWarningAnnouncer`).
/// A warning's distance is from the car (`at_m` counts from 0 at every fix; read it with `traveled_m: 0`).
public enum FreeDriveAlerts {
    /// A curve is worth an alert when its advisory speed (horizon.md "curve") is under the limit in force and under this
    /// fraction of the speed the car is doing; a sharp one (`tight`) when under `sharp`. A car going slowly gets none.
    public static let curveMargin = 0.9, sharp = 0.65, minCurveSpeed_mps = 5.0

    /// `vehicle`: the profile sent with the horizon (nil for a car: then a vehicle limit is never shown, only ones known to block).
    /// `cameras`: speed cameras allowed and wanted here (`SpeedCameraAlerts.enabled`). Nearest first.
    /// `police`: the driver's saved spots; they need the car's position and course.
    public static func warnings(_ s: AheadState, speed_mps: Double, vehicle: Vehicle?, cameras: Bool,
                                reports: [RoadReport] = [], here: GeoPoint? = nil, course: Double? = nil, listed: [ListedCamera] = []) -> [RoadWarning] {
        var out: [RoadWarning] = []
        for f in s.features {
            guard let kind = RoadWarnings.kind(f.type), !kind.isLimit, kind != .speedCamera || cameras else { continue }
            var w = RoadWarning(kind: kind, at_m: f.distance_m, location: GeoPoint(latitude: f.location.lat, longitude: f.location.lon))
            w.detail = f.detail
            if kind == .hazard, f.detail == "school_zone" { w.kind = .schoolZone }
            if let m = out.last(where: { $0.kind == w.kind }), w.at_m - m.at_m < RoadWarnings.mergeWithin_m { continue }
            if kind == .speedCamera, let l = SlowDown.taggedLimit(f.detail) { w.limit = l.0; w.limitUnit = l.1 }
            out.append(w)
        }
        if let here, let course, course >= 0 {
            out += SlowDown.reports(reports, from: here, course: course)
            if cameras {
                for c in CameraList.ahead(listed, from: here, course: course)
                where !out.contains(where: { $0.kind == .speedCamera && abs($0.at_m - c.at_m) < RoadWarnings.sameCamera_m }) { out.append(c) }
            }
        }
        if let r = s.restriction, r.blocks_vehicle == true, let kind = RoadWarnings.kind(r.type), kind.isLimit {
            var w = RoadWarning(kind: kind, at_m: r.distance_m, location: GeoPoint(latitude: 0, longitude: 0))
            w.length_m = r.length_m; w.value = r.value; w.vehicleValue = RoadWarnings.vehicleValue(kind, vehicle)
            w.emphasis = .exceeded; w.key = r.key
            out.append(w)
        }
        if let c = s.curve, c.belowLimit, speed_mps >= minCurveSpeed_mps, c.advisory_mps < speed_mps * curveMargin {
            var w = RoadWarning(kind: .curve, at_m: c.distance_m, location: GeoPoint(latitude: 0, longitude: 0))
            w.length_m = c.length_m; w.value = c.advisory_mps; w.detail = c.direction; w.key = c.key
            if c.advisory_mps < speed_mps * sharp { w.emphasis = .tight }
            out.append(w)
        }
        return out.sorted { $0.at_m < $1.at_m }
    }

    /// The chip and the alerts in view on this fix. `speed_mps` is the GPS speed, or the limit's when the GPS has none.
    public static func selection(_ s: AheadState, speed_mps: Double, vehicle: Vehicle?, cameras: Bool,
                                 reports: [RoadReport] = [], here: GeoPoint? = nil, course: Double? = nil, listed: [ListedCamera] = []) -> RoadWarnings.Selection {
        let v = speed_mps >= 0 ? speed_mps : s.speedLimit?.limit_mps ?? 0
        return RoadWarnings.select(warnings(s, speed_mps: v, vehicle: vehicle, cameras: cameras, reports: reports, here: here, course: course, listed: listed), traveled_m: 0, speed_mps: v, laneStage: false, toStep_m: .infinity)
    }
}
