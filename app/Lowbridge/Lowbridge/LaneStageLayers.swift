import LowbridgeEngine
import LowbridgeGuidance
import MapLibre
import UIKit

/// What the map shows of the lane stage (LB-068): the corridor of the lane moment the car is in, and whether to draw it
/// (lane estimate at least 80%). `id` changes only when the moment does, so the source is filled once per moment.
struct LaneStageOverlay: Equatable {
    var id: String
    var corridor: LaneCorridor
    var showLanes: Bool
    /// Rail crossings, stop lines and signals between the car and the maneuver (LB-041 `laneStageMarkers`), painted on
    /// the road in the lane scene.
    var markers: [Marker] = []
    /// The dotted amber path from the car into the lane to be in; empty when there is no move to make or the lane is unknown.
    var path: [CLLocationCoordinate2D] = []
    /// The violet route from the car into the lanes drawn (`LaneMove.lead`); it follows the car.
    var lead: [CLLocationCoordinate2D] = []
    struct Marker: Equatable {
        var id: String, kind: RoadWarning.Kind, at: CLLocationCoordinate2D, bearing: Double
        static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    }
    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.showLanes == b.showLanes && a.markers == b.markers && a.path.count == b.path.count
            && zip(a.path, b.path).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
            && a.lead.count == b.lead.count && a.lead.first?.latitude == b.lead.first?.latitude && a.lead.first?.longitude == b.lead.first?.longitude
    }
}

extension RouteModel {
    /// Lanes to move for the exit or fork in the lane stage (positive: right); nil unless lanes are drawn and yours is known.
    var lanesToMove: Int? {
        guard navigating, !lostRoute, laneStage?.showLanes == true, let s = laneStage, let e = laneEstimate,
              let m = route?.lane_moments?.first(where: { $0.maneuver_index == s.maneuverIndex }) else { return nil }
        guard let n = LaneMove.lanes(current: e.lane, laneCount: e.probabilities.count, moment: m), let lane = e.lane, let p = progress,
              let cs = route?.lane_corridors, cs.indices.contains(s.corridorIndex),
              !LaneMove.path(corridor: cs[s.corridorIndex], from: p.snappedPoint, move: n, current: lane).isEmpty else { return nil }  // the lane is there
        if trapSides(p).contains(n > 0 ? "right" : "left") { return nil }  // not into a lane that leaves first
        return n
    }

    /// The lane stage while navigating, for the map; nil outside a lane moment's window.
    var laneStageOverlay: LaneStageOverlay? {
        guard navigating, let s = laneStage, let cs = route?.lane_corridors, cs.indices.contains(s.corridorIndex) else { return nil }
        var o = LaneStageOverlay(id: "\(routeID)-\(s.maneuverIndex)", corridor: cs[s.corridorIndex], showLanes: s.showLanes)
        if s.showLanes { o.markers = laneStageMarkers.map { .init(id: $0.id, kind: $0.kind, at: .init(latitude: $0.location.latitude, longitude: $0.location.longitude), bearing: bearing(at: $0.location)) } }
        if s.showLanes, let p = progress, let r = route {
            o.lead = LaneMove.lead(corridor: cs[s.corridorIndex], route: r.geometry.coordinates, from: p.snappedPoint).map { .init(latitude: $0.latitude, longitude: $0.longitude) }
        }
        if s.showLanes, let n = lanesToMove, let lane = laneEstimate?.lane, let p = progress {
            o.path = LaneMove.path(corridor: cs[s.corridorIndex], from: p.snappedPoint, move: n, current: lane).map { .init(latitude: $0.latitude, longitude: $0.longitude) }
        }
        return o
    }

    /// Direction of the route line at its vertex nearest `p`, degrees from north (markers are few: a linear scan is fine).
    private func bearing(at p: GeoPoint) -> Double {
        guard line.count > 1 else { return 0 }
        let k = cos(p.latitude * .pi / 180)
        let i = line.indices.min { a, b in
            hypot(line[a].latitude - p.latitude, (line[a].longitude - p.longitude) * k) < hypot(line[b].latitude - p.latitude, (line[b].longitude - p.longitude) * k)
        } ?? 0
        let a = line[min(i, line.count - 2)], b = line[min(i, line.count - 2) + 1]
        return (atan2((b.longitude - a.longitude) * k, b.latitude - a.latitude) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
}

/// Runs the lane stage on the map: the layers (`LaneStageLayers`), their fades, and the camera blend.
/// Owned by `MapView.Coordinator`.
final class LaneStageDriver {
    private(set) var mix = LaneStageMix()
    private var stage: LaneStageOverlay?
    private var lastCamera = CACurrentMediaTime()
    var dark = false

    /// A new moment fills the source once; drawing switches fade the lanes in or out over 2 s (and the route line the
    /// other way). Below 80% nothing is drawn and the route line stays, so the road and ramp curve is still shown.
    func update(_ map: MLNMapView, _ new: LaneStageOverlay?) {
        guard new != stage else { return }
        let old = stage
        stage = new
        guard let style = map.style else { return }
        if let n = new {
            if n.id != old?.id { LaneStageLayers.fill(style, n.corridor) }
            if n.markers != old?.markers { LaneStageLayers.fillMarkers(style, n.markers) }
            LaneStageLayers.fillPath(style, n.path)
            LaneStageLayers.fillLead(style, n.lead)
        } else {  // the stage is over: keep the geometry while it fades out, then empty the sources
            DispatchQueue.main.asyncAfter(deadline: .now() + LaneStageLayers.fadeSeconds) { [weak self, weak style] in
                guard let self, let style, self.stage == nil else { return }
                LaneStageLayers.fill(style, nil); LaneStageLayers.fillMarkers(style, []); LaneStageLayers.fillPath(style, []); LaneStageLayers.fillLead(style, [])
            }
        }
        let on = new?.showLanes == true
        if on != (old?.showLanes == true) {
            LaneStageLayers.fade(style, on: on)
            print("LANESTAGE \(on ? "on" : "off") \(new?.id ?? old?.id ?? "")", String(format: "t=%.1f", CACurrentMediaTime()))
        }
    }

    /// After every style load (look or Light/Dark switch): runtime layers are gone, add them again in the new colors.
    func reapply(_ style: MLNStyle) {
        LaneStageLayers.install(style, dark: dark)
        LaneStageLayers.fill(style, stage?.corridor)
        LaneStageLayers.fillMarkers(style, stage?.markers ?? [])
        LaneStageLayers.fillPath(style, stage?.path ?? [])
        LaneStageLayers.fillLead(style, stage?.lead ?? [])
        LaneStageLayers.fade(style, on: stage?.showLanes == true, seconds: 0)
    }

    static let lanePitch = 60.0
    private var lastLaneID: String?
    private var lastLaneWidth = 12.0
    private var lastLaneDistance = 60.0

    /// Ground width wanted at the car, in metres: both branches and the gore fit between the car and 60 m ahead. The
    /// polygons' edges are clipped at those distances because the engine simplifies straight runs.
    private func laneWidth(_ c: LaneCorridor, progress p: GuidanceProgress, size: CGSize) -> Double {
        let w = Double(size.width), h = Double(size.height)
        let k = w * sin(Self.lanePitch * .pi / 180) / (1.5 * h)  // how much wider the view is per metre ahead
        let origin = p.snappedPoint, north = 111_319.49, east = north * cos(origin.latitude * .pi / 180)
        let heading = p.bearing * .pi / 180, co = cos(heading), si = sin(heading)
        func local(_ q: [Double]) -> SIMD2<Double> {  // x right of the car, y ahead of it
            let e = (q[0] - origin.longitude) * east, n = (q[1] - origin.latitude) * north
            return SIMD2(e * co - n * si, e * si + n * co)
        }
        var width = 12.0, found = false
        func include(_ q: SIMD2<Double>) {
            width = max(width, 2 * abs(q.x) / (q.y < 0 ? 0.90 : 0.70) - k * q.y)
            found = true
        }
        func scan(_ line: [[Double]]) {
            var previous: SIMD2<Double>?
            for coord in line where coord.count >= 2 {
                let b = local(coord)
                if b.y >= -8 && b.y <= 60 { include(b) }
                if let a = previous {
                    for y in [-8.0, 0.0, 60.0] where (a.y - y) * (b.y - y) < 0 {
                        let t = (y - a.y) / (b.y - a.y)
                        include(SIMD2(a.x + (b.x - a.x) * t, y))
                    }
                }
                previous = b
            }
        }
        for lane in c.lanes { scan(lane.polygon) }
        if let gore = c.gore { scan(gore.polygon) }
        for mark in c.markings { scan(mark.line) }
        // start pulling back before the route's bearing swings onto the branch at the junction
        if p.step == c.maneuver_index { width = max(width, 35 - 0.5 * p.toStep_m) }
        return found && width.isFinite ? width : 48
    }

    /// Camera for the next `dt` seconds of following: the cruise camera (700 m, 55°) blended toward the lane camera by the
    /// stage mix. `across` is MapLibre's eye-to-centre distance, not the width of road on screen: the width wanted is
    /// converted here (30° vertical field of view), and the map's zoom limit is 21 while following.
    func camera(dt: Double, progress p: GuidanceProgress, size: CGSize) -> (across: Double, pitch: Double) {
        let now = CACurrentMediaTime()
        let elapsed = max(0, now - lastCamera)
        let on = stage?.showLanes == true
        mix.advance(on: on, dt: elapsed)
        lastCamera = now
        let m = mix.peek(on: on, dt: dt)
        if let stage, on, size.width > 0, size.height > 0 {
            let wanted = laneWidth(stage.corridor, progress: p, size: size)
            // widen at once; tighten at most 0.15 zoom levels a second within the same stage
            if lastLaneID == stage.id { lastLaneWidth = max(wanted, lastLaneWidth * pow(2, -0.15 * elapsed)) }
            else { lastLaneWidth = wanted; lastLaneID = stage.id }
            lastLaneDistance = lastLaneWidth * Double(size.height / size.width) / (2 * tan(Double.pi / 12))
        } else if mix.progress == 0 {
            lastLaneID = nil
        }
        return (exp(log(700) + (log(lastLaneDistance) - log(700)) * m), 55 + (Self.lanePitch - 55) * m)
    }
}

/// MapLibre layers for a lane corridor (route.md "Lane corridors", LB-066): lane strips, target lanes in blue with
/// chevrons, painted markings, the gore and the sign arrows on the lanes. No overhead sign. Colors are `Theme` tokens
/// for the iPhone's Light or Dark appearance. Lanes sit above the route line and below the labels.
enum LaneStageLayers {
    static let source = "lane_stage"
    static let markerSourceID = "lane_stage_markers"
    static let pathSourceID = "lane_stage_path"
    static let leadSourceID = "lane_stage_lead"
    static let layers = ["lane_scrim", "lane_asphalt", "lane_gore", "lane_gore_hatch", "lane_target", "lane_chevrons",
                         "lane_marks_solid", "lane_marks_dashed", "lane_lead", "lane_arrows", "lane_road_markers", "lane_move_path",
                         "lane_turn_casing", "lane_turn", "lane_turn_head"]
    /// The route layers faded out while lanes are drawn (their own opacities are restored after).
    static let routeLayers = ["route_done_casing", "route_done", "route_glow", "route_casing", "route_line", "route_core", "maneuver_casing", "maneuver"]
    private static var routeOpacity: [String: NSExpression] = [:]
    /// Road names and shields would sit on the lanes: faded out with the route line.
    static let labelLayers = ["road_label_minor", "road_label_major", "shields"]
    private static var labelsGeneration = 0
    private static var installedDark = false  // the colors of the style loaded last
    static let fadeSeconds = LaneStageMix.seconds

    /// Adds the (empty) source, images and layers, all at opacity 0. Call after every style load.
    static func install(_ style: MLNStyle, dark: Bool) {
        guard style.source(withIdentifier: source) == nil else { return }
        installedDark = dark
        let src = MLNShapeSource(identifier: source, shape: nil, options: nil)
        style.addSource(src)
        func c(_ t: Theme.Token) -> NSExpression { NSExpression(forConstantValue: UIColor(hex: t.hex(dark: dark))) }
        let role = { (r: String) in NSPredicate(format: "role == %@", r) }
        // Sort: the branch not taken first, then the approach, then the route branch, so where one lane feeds both
        // branches the route's lanes are drawn on top (tech lead, #208).
        let sort = NSExpression(mglJSONObject: ["match", ["get", "branch"], "other", 0, "approach", 1, 2])

        let asphalt = MLNFillStyleLayer(identifier: "lane_asphalt", source: src)
        asphalt.predicate = role("lane")
        asphalt.fillColor = c(Theme.laneAsphalt); asphalt.fillOutlineColor = c(Theme.laneAsphalt)
        asphalt.fillSortKey = sort

        let gore = MLNFillStyleLayer(identifier: "lane_gore", source: src)
        gore.predicate = role("gore")
        gore.fillColor = c(Theme.laneGore)
        style.setImage(hatch(Theme.laneMarking.hex(dark: dark)), forName: "lane-hatch")
        let hatchLayer = MLNFillStyleLayer(identifier: "lane_gore_hatch", source: src)
        hatchLayer.predicate = role("gore")
        hatchLayer.fillPattern = NSExpression(forConstantValue: "lane-hatch")

        let target = MLNFillStyleLayer(identifier: "lane_target", source: src)
        target.predicate = NSPredicate(format: "role == 'lane' AND target == YES")
        target.fillColor = c(Theme.laneTarget); target.fillOutlineColor = c(Theme.laneTarget)
        target.fillSortKey = sort

        style.setImage(chevron(Theme.laneChevron.hex(dark: dark)), forName: "lane-chevron")
        // A line pattern along the target lanes' centrelines: drawn by the line shader, so no symbol placement per frame.
        let chevrons = MLNLineStyleLayer(identifier: "lane_chevrons", source: src)
        chevrons.predicate = role("path")
        chevrons.linePattern = NSExpression(forConstantValue: "lane-chevron")
        chevrons.lineWidth = metres(2.0, image: 1)
        chevrons.lineJoin = NSExpression(forConstantValue: "round")

        let paint = NSExpression(mglJSONObject: ["match", ["get", "color"], "yellow", Theme.laneYellow.hex(dark: dark),
                                                ["match", ["get", "type"], "lane_line", Theme.laneDash.hex(dark: dark), Theme.laneMarking.hex(dark: dark)]])
        let solid = MLNLineStyleLayer(identifier: "lane_marks_solid", source: src)
        solid.predicate = NSPredicate(format: "role == 'mark' AND dashed == NO")
        let dashed = MLNLineStyleLayer(identifier: "lane_marks_dashed", source: src)
        dashed.predicate = NSPredicate(format: "role == 'mark' AND dashed == YES")
        for l in [solid, dashed] {
            l.lineColor = paint
            l.lineCap = NSExpression(forConstantValue: "butt")
            l.lineJoin = NSExpression(forConstantValue: "round")
        }
        solid.lineWidth = metres(0.24, image: 1)
        dashed.lineWidth = metres(0.20, image: 1)
        dashed.lineDashPattern = NSExpression(forConstantValue: [3 / 0.20, 9 / 0.20])  // 3 m dash, 9 m gap (route.md)

        let arrows = MLNSymbolStyleLayer(identifier: "lane_arrows", source: src)
        arrows.predicate = role("arrow")
        arrows.iconImageName = NSExpression(forKeyPath: "image")
        arrows.iconRotation = NSExpression(forKeyPath: "bearing")
        arrows.iconRotationAlignment = NSExpression(forConstantValue: "map")
        arrows.iconPitchAlignment = NSExpression(forConstantValue: "map")
        arrows.iconAllowsOverlap = NSExpression(forConstantValue: true)
        arrows.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        arrows.iconScale = metres(6, image: Double(arrowSize.height))  // painted arrows are about 6 m long

        // Road warnings in the lane stage (LB-041): a stop bar across the road at the stop line, signal or crossing, with
        // the painted word or symbol just before it.
        let markerSource = MLNShapeSource(identifier: markerSourceID, shape: nil, options: nil)
        style.addSource(markerSource)
        for k in [RoadWarning.Kind.stop, .giveWay, .signals, .railCrossing] { style.setImage(roadMarker(k, dark: dark), forName: "lane-marker-\(k.rawValue)") }
        let markers = MLNSymbolStyleLayer(identifier: "lane_road_markers", source: markerSource)
        markers.iconImageName = NSExpression(forKeyPath: "image")
        markers.iconRotation = NSExpression(forKeyPath: "bearing")
        markers.iconRotationAlignment = NSExpression(forConstantValue: "map")
        markers.iconPitchAlignment = NSExpression(forConstantValue: "map")
        markers.iconAnchor = NSExpression(forConstantValue: "top")  // the bar is the top edge, at the feature; the marking is painted before it
        markers.iconAllowsOverlap = NSExpression(forConstantValue: true)
        markers.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        markers.iconScale = metres(markerSize_m, image: Double(markerImage.width))

        // "you vs target": a dotted amber path from the car into the lane to be in
        let pathSource = MLNShapeSource(identifier: pathSourceID, shape: nil, options: nil)
        style.addSource(pathSource)
        let movePath = MLNLineStyleLayer(identifier: "lane_move_path", source: pathSource)
        movePath.lineColor = c(Theme.act)
        movePath.lineWidth = NSExpression(forConstantValue: 7)
        movePath.lineCap = NSExpression(forConstantValue: "round")
        movePath.lineDashPattern = NSExpression(forConstantValue: [0.01, 1.8])

        // the route from the car into the lanes, on the road where the route line is hidden under it
        let leadSource = MLNShapeSource(identifier: leadSourceID, shape: nil, options: nil)
        style.addSource(leadSource)
        let lead = MLNLineStyleLayer(identifier: "lane_lead", source: leadSource)
        lead.lineColor = c(Theme.laneTarget)
        lead.lineWidth = metres(1.8, image: 1)
        lead.lineCap = NSExpression(forConstantValue: "round")
        lead.lineJoin = NSExpression(forConstantValue: "round")

        // the white turn arrow along the lane to be in, from before the split into the branch
        let turnCasing = MLNLineStyleLayer(identifier: "lane_turn_casing", source: src)
        let turn = MLNLineStyleLayer(identifier: "lane_turn", source: src)
        for (l, colour, width) in [(turnCasing, c(Theme.maneuverCasing), 1.3), (turn, c(Theme.laneTurnArrow), 0.8)] {
            l.predicate = role("turn")
            l.lineColor = colour
            l.lineCap = NSExpression(forConstantValue: "round")
            l.lineJoin = NSExpression(forConstantValue: "round")
            l.lineWidth = metres(width, image: 1)
        }
        style.setImage(turnHead(fill: Theme.laneTurnArrow.hex(dark: dark), edge: Theme.maneuverCasing.hex(dark: dark)), forName: "lane-turn-head")
        let head = MLNSymbolStyleLayer(identifier: "lane_turn_head", source: src)
        head.predicate = role("turnHead")
        head.iconImageName = NSExpression(forConstantValue: "lane-turn-head")
        head.iconRotation = NSExpression(forKeyPath: "bearing")
        head.iconRotationAlignment = NSExpression(forConstantValue: "map")
        head.iconPitchAlignment = NSExpression(forConstantValue: "map")
        head.iconAllowsOverlap = NSExpression(forConstantValue: true)
        head.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        head.iconScale = metres(3.2, image: Double(turnHeadSize))

        // the surroundings dim while the lanes are drawn
        let scrim = MLNBackgroundStyleLayer(identifier: "lane_scrim")
        scrim.backgroundColor = NSExpression(forConstantValue: UIColor(hex: dark ? "#090E17" : "#E3E8F0"))
        scrim.backgroundOpacity = NSExpression(forConstantValue: 0)

        let below = style.layer(withIdentifier: "water_label") ?? style.layer(withIdentifier: "maneuver_arrow")
        for l in [scrim, asphalt, gore, hatchLayer, target, chevrons, solid, dashed, lead, arrows, markers, movePath, turnCasing, turn, head] as [MLNStyleLayer] {
            if let below { style.insertLayer(l, below: below) } else { style.addLayer(l) }
        }
        routeOpacity = [:]
        for id in routeLayers {
            if let l = style.layer(withIdentifier: id) as? MLNLineStyleLayer { routeOpacity[id] = l.lineOpacity }
        }
        fade(style, on: false, seconds: 0)
    }

    /// Fills the source with one corridor (nil: empty). Sign-arrow images are made here, one per indication set.
    static func fill(_ style: MLNStyle, _ c: LaneCorridor?) {
        guard let src = style.source(withIdentifier: source) as? MLNShapeSource else { return }
        guard let c else { src.shape = nil; return }
        var features: [MLNShape & MLNFeature] = []
        func ll(_ p: [Double]) -> CLLocationCoordinate2D { .init(latitude: p[1], longitude: p[0]) }
        func polygon(_ ring: [[Double]], _ attrs: [String: Any]) {
            var pts = ring.map(ll)
            let f = MLNPolygonFeature(coordinates: &pts, count: UInt(pts.count))
            f.attributes = attrs; features.append(f)
        }
        func line(_ l: [[Double]], _ attrs: [String: Any]) {
            guard l.count > 1 else { return }
            var pts = l.map(ll)
            let f = MLNPolylineFeature(coordinates: &pts, count: UInt(pts.count))
            f.attributes = attrs; features.append(f)
        }
        var paths: [[[Double]]] = []
        let order = ["other": 0, "approach": 1, "route": 2]
        for lane in c.lanes.sorted(by: { order[$0.branch, default: 1] < order[$1.branch, default: 1] }) {
            let target = LaneMove.leadsToManeuver(lane, in: c)  // never the merge lane that ends before the exit
            polygon(lane.polygon, ["role": "lane", "branch": lane.branch, "target": target])
            if target { paths.append(lane.centerline) }  // chevrons run along the lanes to be in
        }
        let joined = LaneStageLayers.joined(paths)
        // One lane to be in: the white arrow along it. Two or more: the chevrons on each, since an arrow would pick one of them.
        if joined.count == 1, let path = joined.first, let split = branchStart(c), let arrow = turnArrow(path, around: split) {
            line(arrow.line, ["role": "turn"])
            let f = MLNPointFeature(); f.coordinate = ll(arrow.line[arrow.line.count - 1])
            f.attributes = ["role": "turnHead", "bearing": arrow.bearing]
            features.append(f)
        } else {
            for path in joined { line(path, ["role": "path"]) }
        }
        if let g = c.gore { polygon(g.polygon, ["role": "gore"]) }
        for m in c.markings {
            line(m.line, ["role": "mark", "type": m.type, "color": m.color, "dashed": m.style == "dashed"])
        }
        for a in c.arrows {
            let name = "lane-arrow-\(a.indications.joined(separator: "+"))-\(a.active_indication ?? "-")\(a.target ? "-t" : "")"
            if style.image(forName: name) == nil { style.setImage(arrow(a, dark: installedDark), forName: name) }
            let f = MLNPointFeature(); f.coordinate = ll(a.at)
            f.attributes = ["role": "arrow", "image": name, "bearing": a.bearing_deg]
            features.append(f)
        }
        src.shape = MLNShapeCollectionFeature(shapes: features)
    }

    /// Where the route's branch leaves the approach: the first point of a route-branch lane to be in ([lon, lat]).
    static func branchStart(_ c: LaneCorridor) -> [Double]? {
        c.lanes.first { $0.branch == "route" && LaneMove.leadsToManeuver($0, in: c) && $0.centerline.count > 1 }?.centerline.first
    }

    static let turnBefore_m = 45.0, turnAfter_m = 55.0

    /// The stretch of a lane's centreline from `turnBefore_m` before the point nearest `split` to `turnAfter_m` after it, and
    /// the direction it ends in; nil when the line does not pass the split.
    static func turnArrow(_ path: [[Double]], around split: [Double]) -> (line: [[Double]], bearing: Double)? {
        let k = cos(split[1] * .pi / 180) * 111_195
        func xy(_ p: [Double]) -> SIMD2<Double> { SIMD2((p[0] - split[0]) * k, (p[1] - split[1]) * 111_195) }
        var along = [0.0]
        for i in path.indices.dropFirst() {
            let d = xy(path[i]) - xy(path[i - 1])
            along.append(along[i - 1] + hypot(d.x, d.y))
        }
        guard let near = path.indices.min(by: { hypot(xy(path[$0]).x, xy(path[$0]).y) < hypot(xy(path[$1]).x, xy(path[$1]).y) }) else { return nil }
        let from = max(along[near] - turnBefore_m, 0), to = min(along[near] + turnAfter_m, along[along.count - 1])
        guard to - from > 20 else { return nil }
        func at(_ m: Double) -> [Double] {
            let i = max(along.firstIndex { $0 >= m } ?? along.count - 1, 1)
            let t = (m - along[i - 1]) / max(along[i] - along[i - 1], 0.01), a = path[i - 1], b = path[i]
            return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]
        }
        var out = [at(from)]
        for i in path.indices where along[i] > from && along[i] < to { out.append(path[i]) }
        out.append(at(to))
        let d = xy(out[out.count - 1]) - xy(at(to - 5))
        return (out, (atan2(d.x, d.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360))
    }

    static let turnHeadSize: CGFloat = 64

    /// The arrow's head, pointing up, with a thin violet edge.
    static func turnHead(fill: String, edge: String) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: turnHeadSize, height: turnHeadSize)).image { _ in
            let s = turnHeadSize, p = UIBezierPath()
            p.move(to: CGPoint(x: s / 2, y: 4)); p.addLine(to: CGPoint(x: s - 4, y: s - 6))
            p.addLine(to: CGPoint(x: s / 2, y: s - 18)); p.addLine(to: CGPoint(x: 4, y: s - 6)); p.close()
            p.lineWidth = 6; p.lineJoinStyle = .round
            UIColor(hex: edge).setStroke(); p.stroke()
            UIColor(hex: fill).setFill(); p.fill()
        }
    }

    static func fillLead(_ style: MLNStyle, _ lead: [CLLocationCoordinate2D]) {
        guard let src = style.source(withIdentifier: leadSourceID) as? MLNShapeSource else { return }
        var p = lead
        src.shape = p.count > 1 ? MLNPolylineFeature(coordinates: &p, count: UInt(p.count)) : nil
    }

    static func fillPath(_ style: MLNStyle, _ path: [CLLocationCoordinate2D]) {
        guard let src = style.source(withIdentifier: pathSourceID) as? MLNShapeSource else { return }
        var p = path
        src.shape = p.count > 1 ? MLNPolylineFeature(coordinates: &p, count: UInt(p.count)) : nil
    }

    /// Chains centre lines that meet end to start (within about 3 m), so the chevrons run on without restarting.
    static func joined(_ lines: [[[Double]]]) -> [[[Double]]] {
        func meets(_ a: [Double], _ b: [Double]) -> Bool { abs(a[0] - b[0]) < 0.000035 && abs(a[1] - b[1]) < 0.00003 }
        var out = lines.filter { $0.count > 1 }
        var i = 0
        while i < out.count {
            if let end = out[i].last, let j = out.indices.first(where: { $0 != i && meets(end, out[$0][0]) }) {
                out[i] += out[j].dropFirst()
                out.remove(at: j)
                if j < i { i -= 1 }
            } else {
                i += 1
            }
        }
        return out
    }

    /// Puts the lane-stage road warnings on the road (an empty list clears them).
    static func fillMarkers(_ style: MLNStyle, _ markers: [LaneStageOverlay.Marker]) {
        guard let src = style.source(withIdentifier: markerSourceID) as? MLNShapeSource else { return }
        src.shape = MLNShapeCollectionFeature(shapes: markers.map { m in
            let f = MLNPointFeature(); f.coordinate = m.at
            f.attributes = ["image": "lane-marker-\(m.kind.rawValue)", "bearing": m.bearing]
            return f
        })
    }

    /// Lanes in (`on`) or out over `seconds`; the route line and road labels the opposite way. (LB-074 landmarks hide
    /// through `Landmarks.Stage.lane`, set from the same lane stage in `MapScreen`.)
    static func fade(_ style: MLNStyle, on: Bool, seconds: Double = fadeSeconds) {
        let t = MLNTransition(duration: seconds, delay: 0)
        let opacity: [String: Double] = ["lane_asphalt": 1, "lane_gore": 0.55, "lane_gore_hatch": 0.18, "lane_target": 0.94,
                                         "lane_chevrons": 0.9, "lane_marks_solid": 1, "lane_marks_dashed": 1, "lane_lead": 1, "lane_arrows": 0.95, "lane_scrim": installedDark ? 0.76 : 0.68, "lane_road_markers": 1, "lane_move_path": 1]
        for id in layers {
            let v = NSExpression(forConstantValue: on ? opacity[id, default: 1] : 0)
            switch style.layer(withIdentifier: id) {
            case let l as MLNBackgroundStyleLayer: l.backgroundOpacityTransition = t; l.backgroundOpacity = v
            case let l as MLNFillStyleLayer: l.fillOpacityTransition = t; l.fillOpacity = v
            case let l as MLNLineStyleLayer: l.lineOpacityTransition = t; l.lineOpacity = v
            case let l as MLNSymbolStyleLayer: l.iconOpacityTransition = t; l.iconOpacity = v
            default: break
            }
        }
        for id in routeLayers {
            guard let l = style.layer(withIdentifier: id) as? MLNLineStyleLayer else { continue }
            l.lineOpacityTransition = t
            l.lineOpacity = on ? NSExpression(forConstantValue: 0) : routeOpacity[id] ?? NSExpression(forConstantValue: 1)
        }
        if let l = style.layer(withIdentifier: "maneuver_arrow") as? MLNSymbolStyleLayer {
            l.iconOpacityTransition = t; l.iconOpacity = NSExpression(forConstantValue: on ? 0 : 1)
        }
        for id in labelLayers {
            guard let l = style.layer(withIdentifier: id) as? MLNSymbolStyleLayer else { continue }
            l.textOpacityTransition = t; l.iconOpacityTransition = t
            l.textOpacity = NSExpression(forConstantValue: on ? 0 : 1); l.iconOpacity = NSExpression(forConstantValue: on ? 0 : 1)
            if !on { l.isVisible = true }
        }
        // Faded-out labels still cost collision work every frame: switch them off once the fade is over.
        labelsGeneration += 1
        let gen = labelsGeneration
        if on {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak style] in
                guard gen == labelsGeneration, let style else { return }
                for id in labelLayers { style.layer(withIdentifier: id)?.isVisible = false }
            }
        }
    }

    // MARK: sizes in metres

    /// An expression for `m` metres in points at any zoom, as `m / image` (scale of an image `image` px wide or long;
    /// 1 for a width in points). At zoom z one point is 78,271.5 cos(lat) / 2^z m; the lane stage is drawn in North
    /// Carolina, so cos(35.8°) is used (within 3% from 33.8° to 36.6°).
    static func metres(_ m: Double, image: Double) -> NSExpression {
        let k = 78_271.517 * cos(35.8 * .pi / 180)
        let at = { (z: Double) in m * pow(2, z) / k / image }
        return NSExpression(mglJSONObject: ["interpolate", ["exponential", 2], ["zoom"], 12, at(12), 24, at(24)])
    }

    // MARK: images

    /// One repeat of the chevron pattern: the height spans the 2 m wide line, so 160 px is 10 m between chevrons.
    static let chevronSize = CGSize(width: 160, height: 32)
    static let arrowSize = CGSize(width: 48, height: 144)

    /// A chevron pointing along the line (+x), at the start of one pattern repeat.
    static func chevron(_ hex: String) -> UIImage {
        UIGraphicsImageRenderer(size: chevronSize).image { ctx in
            let h = chevronSize.height, p = UIBezierPath()
            p.move(to: CGPoint(x: 2, y: 2)); p.addLine(to: CGPoint(x: 22, y: h / 2)); p.addLine(to: CGPoint(x: 2, y: h - 2))
            p.addLine(to: CGPoint(x: 10, y: h - 2)); p.addLine(to: CGPoint(x: 30, y: h / 2)); p.addLine(to: CGPoint(x: 10, y: 2))
            p.close()
            UIColor(hex: hex).setFill(); p.fill()
        }
    }

    /// A road warning painted on the road, pointing up (the direction of travel), `markerSize_m` square: a stop bar
    /// across the top edge (at the feature) and, before it, STOP, a signal or the RXR crossing mark; yield teeth alone.
    static let markerSize_m = 12.0
    static let markerImage = CGSize(width: 192, height: 192)
    static func roadMarker(_ kind: RoadWarning.Kind, dark: Bool) -> UIImage {
        let paint = UIColor(hex: Theme.laneMarking.hex(dark: dark)), w = markerImage.width, h = markerImage.height
        return UIGraphicsImageRenderer(size: markerImage).image { ctx in
            let g = ctx.cgContext
            paint.setFill(); paint.setStroke()
            func text(_ t: String, _ y: CGFloat, _ size: CGFloat) {  // painted letters are long along the road
                let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: .heavy), .foregroundColor: paint]
                let sz = (t as NSString).size(withAttributes: a)
                g.saveGState(); g.translateBy(x: w / 2, y: y); g.scaleBy(x: 1, y: 1.8)
                (t as NSString).draw(at: CGPoint(x: -sz.width / 2, y: -sz.height / 2), withAttributes: a)
                g.restoreGState()
            }
            switch kind {
            case .giveWay:  // shark teeth along the line, pointing at the driver
                for i in 0..<6 {
                    let x = CGFloat(i) * w / 6, p = UIBezierPath()
                    p.move(to: CGPoint(x: x + 4, y: 2)); p.addLine(to: CGPoint(x: x + w / 6 - 4, y: 2)); p.addLine(to: CGPoint(x: x + w / 12, y: 26))
                    p.close(); p.fill()
                }
            case .railCrossing:
                g.fill(CGRect(x: 0, y: 0, width: w, height: 10))
                g.setLineWidth(10); g.setLineCap(.round)
                g.move(to: CGPoint(x: w * 0.3, y: 40)); g.addLine(to: CGPoint(x: w * 0.7, y: h - 30))
                g.move(to: CGPoint(x: w * 0.7, y: 40)); g.addLine(to: CGPoint(x: w * 0.3, y: h - 30)); g.strokePath()
                for dx in [-w * 0.32, w * 0.32] { g.saveGState(); g.translateBy(x: dx, y: 0); text("R", h / 2 + 5, 30); g.restoreGState() }
            case .signals:
                g.fill(CGRect(x: 0, y: 0, width: w, height: 10))
                let box = CGRect(x: w / 2 - 22, y: 26, width: 44, height: 104)
                g.setLineWidth(6); g.stroke(box.insetBy(dx: 3, dy: 3))
                for i in 0..<3 { g.fillEllipse(in: CGRect(x: w / 2 - 12, y: box.minY + 10 + CGFloat(i) * 30, width: 24, height: 24)) }
            default:  // stop
                g.fill(CGRect(x: 0, y: 0, width: w, height: 10))
                text("STOP", 60, 44)
            }
        }
    }

    /// Diagonal stripes for the gore.
    static func hatch(_ hex: String) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { ctx in
            UIColor(hex: hex).setStroke()
            let p = UIBezierPath(); p.lineWidth = 3
            for o in stride(from: -16.0, through: 16, by: 8) { p.move(to: CGPoint(x: o, y: 16)); p.addLine(to: CGPoint(x: o + 16, y: 0)) }
            p.stroke()
        }
    }

    /// A painted lane arrow: a stem with a head per indication, pointing up (rotated to `bearing_deg` on the map).
    /// The indication this maneuver uses is drawn solid; the others lighter.
    static func arrow(_ a: LaneArrow, dark: Bool) -> UIImage {
        let angle: [String: Double] = ["through": 0, "none": 0, "slight_left": -35, "left": -80, "sharp_left": -120,
                                       "slight_right": 35, "right": 80, "sharp_right": 120, "merge_to_left": -25, "merge_to_right": 25]
        let base = UIColor(hex: Theme.laneSignArrow.hex(dark: dark))
        return UIGraphicsImageRenderer(size: arrowSize).image { ctx in
            let g = ctx.cgContext, w = arrowSize.width, h = arrowSize.height, mid = w / 2, fork = CGPoint(x: mid, y: h * 0.55)
            g.setLineCap(.round); g.setLineJoin(.round); g.setLineWidth(7)
            let inds = a.indications.isEmpty ? ["none"] : a.indications
            for ind in inds.filter({ $0 != a.active_indication }) + inds.filter({ $0 == a.active_indication }) {
                let alpha: CGFloat = a.active_indication == nil || ind == a.active_indication ? 1 : 0.55
                g.setStrokeColor(base.withAlphaComponent(alpha).cgColor); g.setFillColor(base.withAlphaComponent(alpha).cgColor)
                let r = (angle[ind] ?? 0) * .pi / 180, len = h * 0.38
                let dir = CGVector(dx: sin(r), dy: -cos(r))
                let end = CGPoint(x: fork.x + dir.dx * len * (abs(r) > 0.1 ? 0.55 : 1), y: fork.y + dir.dy * len * (abs(r) > 0.1 ? 0.55 : 1))
                g.move(to: CGPoint(x: mid, y: h - 4)); g.addLine(to: fork); g.addLine(to: end); g.strokePath()
                let tip = CGPoint(x: end.x + dir.dx * 12, y: end.y + dir.dy * 12)
                g.move(to: tip)
                g.addLine(to: CGPoint(x: end.x - dir.dy * 11, y: end.y + dir.dx * 11))
                g.addLine(to: CGPoint(x: end.x + dir.dy * 11, y: end.y - dir.dx * 11))
                g.closePath(); g.fillPath()
            }
        }
    }
}

extension UIColor {
    /// "#RRGGBB" (the `Theme.Token` hex values), in sRGB.
    convenience init(hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}
