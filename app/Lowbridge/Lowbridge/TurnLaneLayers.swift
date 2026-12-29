import LowbridgeEngine
import LowbridgeGuidance
import MapLibre
import UIKit

/// City turn lanes on the map (the Inlay design): the stretch of lanes `TurnLanes` (app/Guidance) gives for the car's position, the
/// lane for the turn in violet with a white arrow round the corner. Its own source and layers, apart from the freeway lane stage.
struct TurnLaneOverlay: Equatable {
    var id: String                // route and maneuver
    var block: TurnLaneBlock?     // nil once the car is too close for the lanes to be ahead of it; the closer camera stays
    var slow = false              // a Beginner is slowing down for this turn: the way into the lane is amber, as the route is
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.block?.length_m == b.block?.length_m && a.block?.cut == b.block?.cut && a.slow == b.slow }
}

/// A turn whose way out might cross a mapped crossing, to be looked up in the loaded map tiles.
struct CrossingCheck: Equatable {
    var id: String
    var path: [[Double]]          // [lon, lat]
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

extension RouteModel {
    /// nil away from a city turn with good lane data, in a freeway lane stage, and with the switch off.
    var turnLaneOverlay: TurnLaneOverlay? {
        guard TurnLaneLayers.enabled, navigating, laneStage == nil, !rerouting, let r = route, let p = progress, !p.arrived,
              p.toStep_m <= TurnLanes.show_m, let g = TurnLanes.guide(route: r, step: p.step) else { return nil }
        let turnAt = r.distance_m - p.remaining_m + p.toStep_m  // metres from the start, where the slow stretch for it ends
        return TurnLaneOverlay(id: "\(routeID)-\(p.step)", block: TurnLanes.block(route: r, guide: g, toStep_m: p.toStep_m),
                               slow: slowZone.map { abs($0.upperBound - turnAt) < 40 } ?? false)
    }

    /// Near a turn not yet known to cross a crossing.
    var crossingCheck: CrossingCheck? {
        guard navigating, !rerouting, let r = route, let p = progress, !p.arrived, p.toStep_m <= LookLine.turnWithin_m,
              r.maneuvers.indices.contains(p.step), ["turn", "end of road", "on_ramp"].contains(r.maneuvers[p.step].type) else { return nil }
        let id = "\(routeID)-\(p.step)"
        return crosswalkID == id ? nil : CrossingCheck(id: id, path: Crosswalk.path(route: r, step: p.step))
    }
}

enum TurnLaneLayers {
    /// The one switch for lanes at city turns. They are drawn without a lane estimate, which the freeway lane stage never does
    /// (under 80% sure: no lanes). Set the default to false, or launch with `-cityTurnLanes NO`, to turn them off.
    static var enabled: Bool {
        let d = UserDefaults.standard  // `bool(forKey:)` reads a launch argument's "NO", which is a string
        return d.object(forKey: "cityTurnLanes") == nil || d.bool(forKey: "cityTurnLanes")
    }

    static let source = "turn_lanes"
    /// The white arrow covers at most this much of the end of the path.
    static let arrow_m = 40.0

    static func install(_ style: MLNStyle, dark: Bool) {
        guard style.source(withIdentifier: source) == nil else { return }
        let src = MLNShapeSource(identifier: source, shape: nil, options: nil)
        style.addSource(src)
        func c(_ t: Theme.Token) -> NSExpression { NSExpression(forConstantValue: UIColor(hex: t.hex(dark: dark))) }
        let role = { (r: String) in NSPredicate(format: "role == %@", r) }
        func line(_ id: String, _ predicate: NSPredicate, _ colour: NSExpression, _ metres: Double, round: Bool = false) -> MLNLineStyleLayer {
            let l = MLNLineStyleLayer(identifier: id, source: src)
            l.predicate = predicate
            l.lineColor = colour
            l.lineWidth = LaneStageLayers.metres(metres, image: 1)
            l.lineCap = NSExpression(forConstantValue: round ? "round" : "butt")
            l.lineJoin = NSExpression(forConstantValue: "round")
            return l
        }
        let asphalt = line("turn_lane_asphalt", role("lane"), c(Theme.laneAsphalt), 3.7)
        let paint = NSExpression(mglJSONObject: ["match", ["get", "color"], "yellow", Theme.laneYellow.hex(dark: dark), Theme.laneMarking.hex(dark: dark)])
        let solid = line("turn_lane_marks_solid", NSPredicate(format: "role == 'mark' AND dashed == NO"), paint, 0.3)
        let dashed = line("turn_lane_marks_dashed", NSPredicate(format: "role == 'mark' AND dashed == YES"), paint, 0.25)
        dashed.lineDashPattern = NSExpression(forConstantValue: [3 / 0.25, 3 / 0.25])
        let target = line("turn_lane_target", role("target"), c(Theme.laneTarget), 3.2)
        let also = line("turn_lane_also", role("also"), c(Theme.laneTarget), 3.2)
        also.lineOpacity = NSExpression(forConstantValue: 0.35)
        let path = line("turn_lane_path", role("path"), c(Theme.laneTarget), 3.2, round: true)
        let slow = line("turn_lane_slow", role("slow"), c(Theme.routeSlow), 3.2, round: true)

        let arrows = MLNSymbolStyleLayer(identifier: "turn_lane_arrows", source: src)
        arrows.predicate = role("arrow")
        arrows.iconImageName = NSExpression(forKeyPath: "image")
        arrows.iconRotation = NSExpression(forKeyPath: "bearing")
        arrows.iconScale = LaneStageLayers.metres(6, image: Double(LaneStageLayers.arrowSize.height))

        let turnCasing = line("turn_lane_turn_casing", role("turn"), c(Theme.maneuverCasing), 1.3, round: true)
        let turn = line("turn_lane_turn", role("turn"), c(Theme.laneTurnArrow), 0.8, round: true)
        style.setImage(LaneStageLayers.turnHead(fill: Theme.laneTurnArrow.hex(dark: dark), edge: Theme.maneuverCasing.hex(dark: dark)), forName: "lane-turn-head")
        let head = MLNSymbolStyleLayer(identifier: "turn_lane_head", source: src)
        head.predicate = role("turnHead")
        head.iconImageName = NSExpression(forConstantValue: "lane-turn-head")
        head.iconRotation = NSExpression(forKeyPath: "bearing")
        head.iconScale = LaneStageLayers.metres(3.2, image: Double(LaneStageLayers.turnHeadSize))
        for l in [arrows, head] {
            l.iconRotationAlignment = NSExpression(forConstantValue: "map")
            l.iconPitchAlignment = NSExpression(forConstantValue: "map")
            l.iconAllowsOverlap = NSExpression(forConstantValue: true)
            l.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        }

        // above the street names, so none lies across the painted lanes; below the route's own turn arrow
        let below = style.layer(withIdentifier: "maneuver_casing") ?? style.layer(withIdentifier: "maneuver_arrow")
        for l in [asphalt, solid, dashed, also, target, path, slow, arrows, turnCasing, turn, head] as [MLNStyleLayer] {
            if let below { style.insertLayer(l, below: below) } else { style.addLayer(l) }
        }
    }

    /// Paints one block; nil empties the source.
    static func fill(_ style: MLNStyle, _ block: TurnLaneBlock?, slow: Bool, dark: Bool) {
        guard let src = style.source(withIdentifier: source) as? MLNShapeSource else { return }
        guard let b = block else { src.shape = nil; return }
        var features: [MLNShape & MLNFeature] = []
        func ll(_ p: [Double]) -> CLLocationCoordinate2D { .init(latitude: p[1], longitude: p[0]) }
        func line(_ l: [[Double]], _ attrs: [String: Any]) {
            guard l.count > 1 else { return }
            var pts = l.map(ll)
            let f = MLNPolylineFeature(coordinates: &pts, count: UInt(pts.count))
            f.attributes = attrs; features.append(f)
        }
        func point(_ p: [Double], _ attrs: [String: Any]) {
            let f = MLNPointFeature(); f.coordinate = ll(p); f.attributes = attrs; features.append(f)
        }
        for l in b.lanes + b.targets + b.also { line(l, ["role": "lane"]) }  // asphalt under every lane, violet on top of it
        if b.path.isEmpty { for l in b.targets { line(l, ["role": "target"]) } }  // with one lane the path is its violet
        for l in b.also { line(l, ["role": "also"]) }
        for m in b.marks { line(m.line, ["role": "mark", "dashed": m.dashed, "color": m.yellow ? "yellow" : "white"]) }
        for a in b.arrows {
            let name = "lane-arrow-\(a.indications.joined(separator: "+"))-\(a.active_indication ?? "-")\(a.target ? "-t" : "")"
            if style.image(forName: name) == nil { style.setImage(LaneStageLayers.arrow(a, dark: dark), forName: name) }
            point(a.at, ["role": "arrow", "image": name, "bearing": a.bearing_deg])
        }
        if b.path.count > 1 {
            line(b.path, ["role": "path"])
            if slow { line(b.approach, ["role": "slow"]) }
            // the white arrow is for the corner: it starts just before the stop line, not on the way across to the lane
            let corner = TurnLanes.length(b.path) - TurnLanes.length(b.approach) + 6
            let arrow = tail(b.path, min(arrow_m, corner))
            line(arrow, ["role": "turn"])
            let end = arrow[arrow.count - 1], before = arrow[arrow.count - 2], k = cos(end[1] * .pi / 180)
            let bearing = (atan2((end[0] - before[0]) * k, end[1] - before[1]) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
            point(end, ["role": "turnHead", "bearing": bearing])
        }
        src.shape = MLNShapeCollectionFeature(shapes: features)
    }

    /// The last `m` metres of a line of [lon, lat] points, cut at a vertex.
    private static func tail(_ line: [[Double]], _ m: Double) -> [[Double]] {
        var out = [line[line.count - 1]], total = 0.0
        for p in line.dropLast().reversed() {
            let a = out[out.count - 1], k = cos(a[1] * .pi / 180)
            total += 111_195 * hypot((p[0] - a[0]) * k, p[1] - a[1])
            out.append(p)
            if total >= m { break }
        }
        return out.reversed()
    }

    /// What the last look found, for the UI tests: crossings in the loaded tiles, those near the turn, whether one is crossed.
    static var lastCrossingQuery = "none"

    /// True when a crossing in the loaded map tiles (footway=crossing ways) crosses `path`.
    static func crosses(_ map: MLNMapView, _ path: [[Double]]) -> Bool {
        guard path.count > 1, let source = map.style?.source(withIdentifier: "pm") as? MLNVectorTileSource else { return false }
        let features = source.features(sourceLayerIdentifiers: ["roads"], predicate: NSPredicate(format: "kind_detail == 'crossing'"))
        func coords(_ l: MLNPolyline) -> [[Double]] { (0..<Int(l.pointCount)).map { [l.coordinates[$0].longitude, l.coordinates[$0].latitude] } }
        // The tiles merge a tile's crossings into one feature of many lines, so "near the turn" is asked of each line, not of the feature.
        let all = features.flatMap { f -> [[[Double]]] in
            if let l = f as? MLNPolyline { return [coords(l)] }
            if let m = f as? MLNMultiPolyline { return m.polylines.map(coords) }
            return []
        }
        // only the ones about the turn (within about 300 m): the loaded tiles hold a neighbourhood's worth
        let lines = all.filter { $0.contains { abs($0[1] - path[0][1]) < 0.003 && abs($0[0] - path[0][0]) < 0.004 } }
        let hit = Crosswalk.onPath(lines, path: path)
        lastCrossingQuery = "\(features.count)/\(lines.count)/\(hit ? 1 : 0)"
        return hit
    }
}

/// Runs the city turn lanes on the map: fills them, hides the route's own turn arrow under them, and brings the camera closer.
/// Owned by `MapView.Coordinator`.
final class TurnLaneDriver {
    private var overlay: TurnLaneOverlay?
    private var mix = LaneStageMix()
    private var lastCamera = CACurrentMediaTime()
    private var arrowHidden = false
    private var distance = TurnLanes.widest_m
    var dark = false
    /// The stretch of the route line the lane path stands in for.
    var cut: TurnLaneCut? { overlay?.block?.cut }
    /// The camera at the last fix, for the UI tests: its distance in metres and the stretch cut from the route line.
    static var lastView = "off"

    /// True when the stretch to cut from the route line has changed.
    func update(_ map: MLNMapView, _ new: TurnLaneOverlay?) -> Bool {
        guard new != overlay else { return false }
        let old = cut
        overlay = new
        if let style = map.style { draw(style) }
        return cut != old
    }

    /// After every style load: runtime layers are gone, add them again in the new colours.
    func reapply(_ style: MLNStyle) {
        TurnLaneLayers.install(style, dark: dark)
        arrowHidden = false
        draw(style)
    }

    /// The freeway lane stage fades the route's turn arrow back in when it ends: hide it again if a city turn's arrow is up.
    func keepArrowHidden(_ map: MLNMapView) {
        guard arrowHidden, let style = map.style else { return }
        setArrow(style, hidden: true)
    }

    private func setArrow(_ style: MLNStyle, hidden: Bool) {
        let v = NSExpression(forConstantValue: hidden ? 0 : 1)
        for id in ["maneuver_casing", "maneuver"] { (style.layer(withIdentifier: id) as? MLNLineStyleLayer)?.lineOpacity = v }
        (style.layer(withIdentifier: "maneuver_arrow") as? MLNSymbolStyleLayer)?.iconOpacity = v
    }

    private func draw(_ style: MLNStyle) {
        TurnLaneLayers.fill(style, overlay?.block, slow: overlay?.slow ?? false, dark: dark)
        let hide = (overlay?.block?.path.count ?? 0) > 1  // one white arrow at a time
        guard hide != arrowHidden else { return }
        arrowHidden = hide
        setArrow(style, hidden: hide)
    }

    /// The follow camera for the next `dt` seconds, blended toward the lane camera while at a turn with lanes: close and low,
    /// as close as keeps the corner `toStep_m` ahead below the cards. `mix` is how far the blend has come, 0 to 1.
    func camera(across: Double, pitch: Double, toStep_m: Double, dt: Double) -> (across: Double, pitch: Double, mix: Double) {
        let now = CACurrentMediaTime()
        mix.advance(on: overlay != nil, dt: max(0, now - lastCamera))
        lastCamera = now
        let m = mix.peek(on: overlay != nil, dt: dt)
        if overlay != nil { distance = TurnLanes.cameraDistance(toStep_m: toStep_m) }  // kept while blending back out
        let near = min(distance, across)
        let d = exp(log(across) + (log(near) - log(across)) * m)
        Self.lastView = "\(Int(d))/" + (cut.map { "\(Int($0.before_m))-\(Int($0.after_m))" } ?? "none")
        return (d, pitch + (LaneStageDriver.lanePitch - pitch) * m, m)
    }
}
