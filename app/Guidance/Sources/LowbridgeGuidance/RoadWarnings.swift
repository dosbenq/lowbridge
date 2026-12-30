import Foundation
import LowbridgeEngine

/// Upcoming road warnings (LB-041): stops, signals, rail crossings, school zones, hazards, legal speed cameras, drops in
/// the posted limit, drivers' reports (RoadReports.swift) and the vehicle's limits, read from the route (route.md `road_features`, `speed_limits` and `warnings`). Pure functions of
/// plain values; the app's chip and the spoken alerts only show or say what these return.
public struct RoadWarning: Equatable, Identifiable {
    public enum Kind: String, CaseIterable {
        case stop, giveWay, signals, railCrossing, calming, hazard, speedCamera, schoolZone
        case speedDrop, policeSeen
        case roadReport  // a crash, hazard, closure or roadwork that drivers reported (police are `policeSeen`)
        case height, width, length, weight, axleLoad
        case curve  // free drive (LB-046): a bend the car takes faster than its advisory speed; `value` is that speed (m/s), `detail` the side
        public var isLimit: Bool { [.height, .width, .length, .weight, .axleLoad].contains(self) }
        /// Drawn as markers on the road in the lane stage's 3D scene (concept doc), not in the chip slot.
        public var isLaneMarker: Bool { [.railCrossing, .stop, .giveWay, .signals].contains(self) }
    }
    /// How the route meets a vehicle limit: it fits with room to spare, it fits with little room, or the route had to go around it.
    /// `exceeded` (free drive, where no route avoids anything): the vehicle does not clear the limit ahead. A `curve` is `tight` when sharp.
    public enum Emphasis: Equatable { case normal, tight, avoided, exceeded }

    public var kind: Kind
    public var at_m: Double          // along the route, from its start (a limit: where it starts)
    public var length_m = 0.0        // a limit's stretch
    public var location: GeoPoint
    public var detail = ""           // the tag worth showing (hazard type, all-way stop, camera's maxspeed)
    public var value: Double?        // limits: metres or kilograms, as posted
    public var vehicleValue: Double? // the profile's matching dimension
    public var emphasis = Emphasis.normal
    public var road = ""             // avoided limits: the road the route went around
    public var limit: Int?           // the posted limit at a slow-down spot, as posted; nil where unknown
    public var limitUnit: String?
    public var report: RoadReport?   // what drivers said (RoadReports.swift)
    public var key: String?          // free drive: where it is on the ground, when `location` is not known (a curve, a limit)
    public var id: String { "\(kind.rawValue)@\(Int(at_m.rounded()))" }
    /// Where on the ground: survives a reroute, so a warning is spoken once per place.
    public var placeKey: String { key ?? "\(kind.rawValue)@\(Int((location.latitude * 1e4).rounded())),\(Int((location.longitude * 1e4).rounded()))" }

    public init(kind: Kind, at_m: Double, location: GeoPoint) { self.kind = kind; self.at_m = at_m; self.location = location }
}

public enum RoadWarnings {
    /// A limit the vehicle clears by less than this (height, width: metres; weight: fraction of the limit) is `tight`.
    public static let tightClearance_m = 0.3, tightWeightFraction = 0.1
    /// An avoided limit gets a chip only when the route passes within this of it (else it is only in the route sheet).
    public static let avoidedNear_m = 300.0
    /// Features of one kind closer than this are one warning (signals mapped on both carriageways of a junction).
    public static let mergeWithin_m = 40.0
    /// Wider for cameras: the map and an official list place one camera some way apart.
    public static let sameCamera_m = 120.0

    /// Every warning on `route`, in route order. `cameras`: speed cameras allowed and wanted here (`SpeedCameraAlerts.enabled`).
    /// `vehicle`: the profile sent with the request (nil for a car, which gets no limits from the engine either).
    public static func all(route: Route, vehicle: Vehicle?, cameras: Bool, reports: [RoadReport] = [], listed: [ListedCamera] = []) -> [RoadWarning] {
        var out: [RoadWarning] = []
        for f in route.road_features ?? [] {
            guard let kind = kind(f.type), kind != .speedCamera || cameras else { continue }
            var w = RoadWarning(kind: kind, at_m: f.distance_m, location: GeoPoint(latitude: f.location.lat, longitude: f.location.lon))
            w.length_m = f.length_m; w.detail = f.detail; w.value = f.value
            if kind == .hazard, f.detail == "school_zone" { w.kind = .schoolZone }
            if kind.isLimit, let v = f.value {
                w.vehicleValue = vehicleValue(kind, vehicle)
                if let mine = w.vehicleValue { w.emphasis = tight(kind, limit: v, vehicle: mine) ? .tight : .normal }
            }
            out.append(w)
        }
        // School zones: a speed limit rule whose condition names school hours (OSM maxspeed:conditional "@ (school)"); the
        // graph has no school-zone feature, so these are all we know (route.md "Speed limits").
        let line = route.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        for s in route.speed_limits ?? [] where s.conditions.contains(where: { $0.when.lowercased().contains("school") }) {
            out.append(RoadWarning(kind: .schoolZone, at_m: s.from_m, location: point(along: s.from_m, line) ?? line.first ?? GeoPoint(latitude: 0, longitude: 0)))
        }
        // Limits the route had to go around: placed where the route passes nearest the avoided road.
        for w in route.warnings where w.code == "restriction_detour" || w.code == "unverified_limits" {
            guard let loc = w.location, let kind = limitKind(w.message) else { continue }
            let p = GeoPoint(latitude: loc.lat, longitude: loc.lon)
            let (at, off) = along(p, line)
            guard off <= avoidedNear_m else { continue }  // far from the route: the route sheet's message says it, no chip
            var a = RoadWarning(kind: kind, at_m: at, location: p)
            a.emphasis = .avoided
            a.road = w.message.components(separatedBy: ":").first.map { $0.replacingOccurrences(of: "Avoids ", with: "") } ?? ""
            a.detail = w.message.components(separatedBy: ": ").dropFirst().joined(separator: ": ")
            out.append(a)
        }
        let limits = route.speed_limits ?? []
        out += SlowDown.drops(limits, line: line) + SlowDown.reports(reports, line: line)
        if cameras { out += CameraList.along(listed, line: line) }
        for i in out.indices where out[i].kind.isEnforcement {
            if let l = SlowDown.limit(at: out[i].at_m, limits) ?? SlowDown.taggedLimit(out[i].detail) { out[i].limit = l.0; out[i].limitUnit = l.1 }
        }
        out.sort { $0.at_m < $1.at_m }
        var merged: [RoadWarning] = []
        for w in out {
            let within = w.kind == .speedCamera ? sameCamera_m : mergeWithin_m
            if !w.kind.isLimit, let i = merged.lastIndex(where: { $0.kind == w.kind && w.at_m - $0.at_m < within }) {
                if merged[i].limit == nil { merged[i].limit = w.limit; merged[i].limitUnit = w.limitUnit }
                continue
            }
            merged.append(w)
        }
        return merged
    }

    static func kind(_ type: String) -> RoadWarning.Kind? {
        switch type {
        case "stop": .stop
        case "give_way": .giveWay
        case "traffic_signals": .signals
        case "level_crossing": .railCrossing
        case "traffic_calming": .calming
        case "hazard": .hazard
        case "speed_camera": .speedCamera
        case "maxheight": .height
        case "maxwidth": .width
        case "maxlength": .length
        case "maxweight", "maxweight_hgv": .weight
        case "maxaxleload": .axleLoad
        default: nil
        }
    }

    /// The limit named in a detour warning's message ("12 ft 0 in clearance", "weight limit ...").
    static func limitKind(_ message: String) -> RoadWarning.Kind? {
        let m = message.lowercased()
        if m.contains("clearance") || m.contains("height") { return .height }
        if m.contains("width") || m.contains("wide") { return .width }
        if m.contains("axle") { return .axleLoad }
        if m.contains("weight") || m.contains(" t,") || m.contains("tons") { return .weight }
        if m.contains("length") || m.contains("long") { return .length }
        return nil
    }

    static func vehicleValue(_ k: RoadWarning.Kind, _ v: Vehicle?) -> Double? {
        switch k {
        case .height: v?.height_m
        case .width: v?.width_m
        case .length: v?.length_m
        case .weight: v?.weight_kg
        case .axleLoad: v?.axle_load_kg
        default: nil
        }
    }

    /// Fits, but with little room: within 0.3 m of a height or width limit, or within 10% of a weight limit.
    public static func tight(_ k: RoadWarning.Kind, limit: Double, vehicle: Double) -> Bool {
        switch k {
        case .height, .width: limit - vehicle < tightClearance_m
        case .weight, .axleLoad: limit - vehicle < limit * tightWeightFraction
        case .length: limit - vehicle < 1
        default: false
        }
    }

    /// Distance along `line` to its vertex nearest `p`, and how far `p` is from that vertex.
    static func along(_ p: GeoPoint, _ line: [GeoPoint]) -> (Double, Double) {
        var best = Double.infinity, at = 0.0, d = 0.0
        for (i, q) in line.enumerated() {
            if i > 0 { d += RouteTracker.meters(line[i - 1], q) }
            let m = RouteTracker.meters(p, q)
            if m < best { best = m; at = d }
        }
        return (at, best)
    }

    static func point(along x: Double, _ line: [GeoPoint]) -> GeoPoint? {
        var d = 0.0
        for i in line.indices.dropFirst() {
            d += RouteTracker.meters(line[i - 1], line[i])
            if d >= x { return line[i] }
        }
        return line.last
    }

    // MARK: what to show now

    /// How far ahead a warning shows: about 25 s of driving at the road's speed, so shorter in town (a 30 mph street:
    /// about 330 m) and longer on highways (65 mph: about 730 m), 150 m to 1200 m. Limits and detours get twice that
    /// (a truck needs time to choose another way), 400 m to 2400 m.
    public static func lookahead_m(speed_mps v: Double, kind: RoadWarning.Kind, emphasis: RoadWarning.Emphasis = .normal) -> Double {
        let base = min(max(max(v, 0) * 25, 150), 1200)
        if kind == .curve { return min(base, 400) }
        return kind.isLimit || emphasis != .normal ? min(max(base * 2, 400), 2400) : base
    }

    /// The lane stage (concept doc): from 805 m (0.5 mi) before a maneuver with a lane moment (route.md `lane_moments`,
    /// LB-067: freeway exits and forks with lanes to pick) until it is done. While it lasts the lane cue owns the slot under
    /// the maneuver card; only a tight vehicle limit comes through, as a one-line banner (LB-087). Ordinary town turns with turn lanes are not a lane stage: the chip keeps its slot there.
    public static let laneStage_m = 805.0
    public static func inLaneStage(hasLaneData: Bool, toStep_m d: Double) -> Bool { hasLaneData && d <= laneStage_m }
    public static func inLaneStage(route: Route, step: Int, toStep_m d: Double) -> Bool {
        inLaneStage(hasLaneData: route.lane_moments?.contains { $0.maneuver_index == step } ?? false, toStep_m: d)
    }

    /// What the slot under the maneuver card shows on this fix. In the lane stage the slot is the lane cue's, except for a tight
    /// vehicle limit (`Selection.compact`).
    public struct Selection: Equatable {
        /// The warning in the chip, and the distance to it (0 while on a limit's stretch). nil: nothing to show, or held.
        public var chip: RoadWarning?
        public var distance_m = 0.0
        /// Lane stage: rail crossings, stop lines and signals between the car and the maneuver. They are for the lane
        /// scene to draw as markers on the road (later lane-stage stories); the chip slot stays with the lane cue.
        public var laneMarkers: [RoadWarning] = []
        /// Lane stage: the other warnings due now, held until the maneuver is done. A tight vehicle limit is never held (LB-087).
        public var held: [RoadWarning] = []
        public var laneStage = false
        /// Lane stage (LB-087): a tight vehicle limit (low clearance, weight, width...), or else a camera or police spot
        /// before the maneuver, interrupts the lane stage. It is `chip`,
        /// to be drawn compact (one line) so it takes the slot under the maneuver card while the card's lane cue stays in view.
        public var compact: Bool { laneStage && chip != nil }
        /// Everything in view that may be spoken, nearest first: what the chip could show (a rail crossing just past a
        /// signal is in here while the chip shows the signal). In the lane stage, only the tight limit that interrupts it.
        public var inView: [RoadWarning] = []
        /// The warnings due besides the one in `chip` that the driver must still see (interface-next: none is dropped for
        /// room). Signals and stop signs stay with the chip; in the lane stage the others are held until the turn is done.
        public var others: [RoadWarning] { inView.filter { $0 != chip && ($0.kind.staysWithCards || $0.emphasis != .normal) } }
        public init() {}
    }

    /// `traveled_m`: route distance already driven. `speed_mps`: the road's speed (the leg's route speed, or GPS).
    /// `laneStage`: the upcoming maneuver has lane data and is within `laneStage_m`; then `toStep_m` bounds the lane stretch.
    public static func select(_ ws: [RoadWarning], traveled_m t: Double, speed_mps v: Double, laneStage: Bool, toStep_m: Double) -> Selection {
        var s = Selection()
        let due = ws.filter { w in
            let ahead = w.at_m - t
            let passed = w.kind.isLimit ? t > w.at_m + max(w.length_m, 0) + 10 : ahead < -10
            return !passed && ahead <= lookahead_m(speed_mps: v, kind: w.kind, emphasis: w.emphasis)
        }
        if laneStage {
            s.laneStage = true
            let end = t + toStep_m
            s.laneMarkers = ws.filter { $0.kind.isLaneMarker && $0.at_m >= t - 10 && $0.at_m <= end }
            // LB-087: a tight vehicle limit is not held (nor spoken late): it takes the slot and may be spoken, never over a turn prompt.
            // Avoided limits, and limits the vehicle clears comfortably, wait with the rest.
            let tight = due.first { $0.kind.isLimit && $0.emphasis == .tight }
            // A camera or police spot before the maneuver would be passed while it waited, so it comes through too, as one line.
            let spot = tight ?? due.first { $0.kind.isEnforcement && $0.at_m <= end }
            s.held = due.filter { $0 != spot && (!$0.kind.isLaneMarker || $0.at_m > end) }
            if let spot {
                s.chip = spot; s.distance_m = max(spot.at_m - t, 0); s.inView = [spot]
            }
            return s
        }
        s.inView = due
        // A tight or avoided limit comes first (it is why this vehicle is on this road); else the nearest, except that a camera
        // or police spot outranks a nearer stop sign or signal.
        var pick = due.first { $0.emphasis != .normal } ?? due.first
        if pick?.emphasis == .normal, pick?.kind.isMinorSign == true { pick = due.first { $0.kind.isEnforcement } ?? pick }
        s.chip = pick
        s.distance_m = pick.map { max($0.at_m - t, 0) } ?? 0
        return s
    }
}

/// Where speed camera alerts are legal (LB-041). Sources (checked 2026-12-15), also listed in results/m4/LB-041.md:
/// - TomTom, "Are TomTom speed camera warnings legal?" (help.tomtom.com/hc/en-gb/articles/34671694910482): banned in
///   Switzerland, Liechtenstein, Cyprus, North Macedonia and Kuwait; Germany does not permit using them while driving;
///   France does not allow the exact location of speed cameras, only "danger zone" alerts.
/// - Germany: StVO § 23 Abs. 1c, 75 EUR and a point (bussgeldkatalog.org/blitzer-app). Switzerland: banned whatever the
///   device, phones included (thelocal.ch, 2025-04-11). France: the 2023 rule for driving-aid apps (connexionfrance.com,
///   "Can apps such as Waze show location of speed cameras on French roads?").
/// - United States: we found no federal or state law against GPS-database camera alerts in apps (what states ban is
///   radar detectors, a different device: Virginia and DC); Waze documents speed camera alerts with no regional
///   exception (support.google.com/waze/answer/7052887). Allowed, on by default.
/// - Canada, the United Kingdom and every other country: not checked from a primary source yet, so unknown.
/// Belgium is not listed: a 2024 proposal (Vias) to ban reports of mobile police checks was not a ban on camera alerts.
/// Countries not in the table: unknown, so off until the driver turns them on.
public enum SpeedCameraAlerts {
    public enum Legality: Equatable { case allowed, banned, dangerZonesOnly, unknown }
    public static let table: [String: Legality] = [
        "US": .allowed,
        "CH": .banned, "LI": .banned, "CY": .banned, "MK": .banned, "KW": .banned, "DE": .banned,
        "FR": .dangerZonesOnly,
    ]
    public static func legality(_ country: String) -> Legality { table[country.uppercased()] ?? .unknown }

    /// Whether cameras are shown and spoken. `setting`: the driver's choice, nil when never set. Never in a country that
    /// bans them, nor in France (only danger zones are allowed there, and the graph has none), whatever was stored.
    /// On by default where allowed; off by default where unknown.
    public static func enabled(country: String, setting: Bool?) -> Bool {
        switch legality(country) {
        case .banned, .dangerZonesOnly: false
        case .allowed: setting ?? true
        case .unknown: setting ?? false
        }
    }
}
