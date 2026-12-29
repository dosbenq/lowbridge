import LowbridgeGuidance
import MapLibre
import SwiftUI

/// LB-099: road signs and traffic lights on the map, along the route ahead. What to draw comes from `MapSigns`
/// (app/Guidance, tested there); this file renders the signs as map images and keeps one symbol layer current.
/// MapLibre's symbol placement does the decluttering on screen: icons that would overlap are dropped, the more
/// important sign wins (sort key), and they shrink with zoom. OSM has no live signal timing, so only places are drawn.
enum RoadSignLayer {  // called from MapLibre's delegate, on the main thread
    static let sourceID = "road_signs", layerID = "road_signs_layer"

    /// Adds the images, source and layer to a freshly loaded style (a look or Light/Dark switch reloads the style).
    static func install(_ style: MLNStyle, dark: Bool, us: Bool, imperial: Bool) {
        for kind in MapSigns.kinds { MainActor.assumeIsolated {
            let w = RoadWarning(kind: kind, at_m: 0, location: GeoPoint(latitude: 0, longitude: 0))
            let sign = Group {  // a traffic light is drawn as one, not as the "signal ahead" road sign
                if kind == .signals { SignalHead().padding(.vertical, 2) } else { WarningSign(warning: w, us: us, imperial: imperial).frame(width: 44, height: 44) }
            }
            .padding(4)
            .shadow(color: dark ? .white.opacity(0.55) : .black.opacity(0.35), radius: 2)  // a halo that reads on either map
            .environment(\.colorScheme, dark ? .dark : .light)
            setImage(style, "sign-" + kind.rawValue, sign)
        } }
        let src = MLNShapeSource(identifier: sourceID, shape: nil, options: nil)
        style.addSource(src)
        let layer = MLNSymbolStyleLayer(identifier: layerID, source: src)
        layer.iconImageName = NSExpression(forKeyPath: "icon")
        layer.iconAllowsOverlap = NSExpression(forConstantValue: false)
        layer.iconIgnoresPlacement = NSExpression(forConstantValue: false)
        layer.symbolSortKey = NSExpression(forKeyPath: "prio")
        layer.iconScale = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)",
                                       [12.5: 0.3, 15: 0.5, 17: 0.72, 19: 0.9])
        layer.minimumZoomLevel = 12.5
        style.addLayer(layer)  // on top: placed first, so the map's own labels give way to a sign
        MainActor.assumeIsolated { SignalLightAnimator.install(style, dark: dark) }
    }

    @MainActor fileprivate static func setImage(_ style: MLNStyle, _ name: String, _ view: some View) {
        let r = ImageRenderer(content: view)
        r.scale = 3
        if let img = r.uiImage { style.setImage(img, forName: name) }
    }

    /// The signs for this fix (empty clears them). `focused`: the light drawn on its mast instead (`SignalLightAnimator`).
    static func update(_ style: MLNStyle, signs: [RoadWarning], focused: String?) {
        guard let src = style.source(withIdentifier: sourceID) as? MLNShapeSource else { return }
        let features: [MLNPointFeature] = LightFocus.smallSigns(signs, focused: focused).map { w in
            let f = MLNPointFeature()
            f.coordinate = CLLocationCoordinate2D(latitude: w.location.latitude, longitude: w.location.longitude)
            f.attributes = ["icon": "sign-" + w.kind.rawValue, "prio": 10 - MapSigns.priority(w.kind)]
            return f
        }
        src.shape = MLNShapeCollectionFeature(shapes: features)
    }
}

/// A traffic light: three lamps, all lit the same and never one "on". The app has no signal timing, so it draws no colour as the
/// light's state, and no lamp ever changes.
private struct SignalHead: View {
    var body: some View {
        VStack(spacing: 2.8) {
            Circle().fill(Theme.warnRed.color); Circle().fill(Theme.warnYellow.color); Circle().fill(Color(red: 0.21, green: 0.76, blue: 0.48))
        }
        .frame(width: 11.2)
        .padding(.horizontal, 5.4).padding(.vertical, 5.4)
        .background(Color(red: 0.11, green: 0.14, blue: 0.18), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.95), lineWidth: 1.5))
        .frame(width: 22, height: 50)
    }
}

/// The head hanging on an arm over the road from a pole beside it, far enough up that the car does not cover it. The image is
/// anchored at its bottom centre, so the head is above the light's point and the pole stands to the right.
private struct SignalMast: View {
    var dark: Bool
    var body: some View {
        let arm = Path { p in
            p.move(to: CGPoint(x: 116, y: 119)); p.addLine(to: CGPoint(x: 116, y: 18))
            p.addQuadCurve(to: CGPoint(x: 106, y: 8), control: CGPoint(x: 116, y: 8))
            p.addLine(to: CGPoint(x: 65, y: 8)); p.addLine(to: CGPoint(x: 65, y: 14))
        }
        ZStack(alignment: .topLeading) {
            arm.stroke(Color.white.opacity(dark ? 0.9 : 1), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 2)
            arm.stroke(Color(red: 0.23, green: 0.26, blue: 0.33), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
            SignalHead().offset(x: 54, y: 12)
        }
        .frame(width: 130, height: 122, alignment: .topLeading)
    }
}

/// Where the car is for the animated light: route distance driven (0 in free drive) and GPS speed (nil: not on the fix).
/// `free`: free drive, where the speed is read from the map's own location.
struct LightFix: Equatable {
    var traveled_m = 0.0, speed_mps: Double?, free = false
}

/// Moves the next traffic light on the map: it rises on a mast as the car comes up to it, rings spread on the road, they settle into
/// one slow breath while stopped, and let go on pulling away. What has the focus is `LightFocusTracker` and each frame is
/// `LightPulse` (app/Guidance, tested there); this class keeps the layers and a display link that runs only while there is something to move.
@MainActor final class SignalLightAnimator: NSObject {
    private static let sourceID = "signal_light", mastID = "signal_light_mast"
    private static let ringIDs = ["signal_light_disc", "signal_light_ripple1", "signal_light_ripple2"]
    private var tracker = LightFocusTracker()
    private weak var map: MLNMapView?
    private var link: CADisplayLink?
    private var focus: LightFocus?, last: LightPulse?
    private var shownAt = 0.0, phaseAt = 0.0, goneAt: Double?
    private var drawn: LightPulse?  // what the layers hold now; nil on a new style
    private var held: MLNTransition?  // the style's own transition, while the waiting breath has it off

    /// The source and layers on a freshly loaded style, above the signs. Everything starts invisible.
    static func install(_ style: MLNStyle, dark: Bool) {
        let ink = dark ? UIColor.white : UIColor(red: 0.11, green: 0.16, blue: 0.27, alpha: 1)
        let src = MLNShapeSource(identifier: sourceID, shape: nil, options: nil)
        style.addSource(src)
        let now = MLNTransition(duration: 0, delay: 0)  // every frame is set here: the style must not ease between them
        for id in ringIDs {
            let c = MLNCircleStyleLayer(identifier: id, source: src)
            c.circlePitchAlignment = NSExpression(forConstantValue: "map")  // lies on the road, not facing the camera
            c.circleColor = NSExpression(forConstantValue: ink)
            c.circleStrokeColor = NSExpression(forConstantValue: ink)
            c.circleRadius = NSExpression(forConstantValue: 0)
            c.circleOpacity = NSExpression(forConstantValue: 0)
            c.circleStrokeOpacity = NSExpression(forConstantValue: 0)
            c.circleRadiusTransition = now; c.circleOpacityTransition = now
            c.circleStrokeWidthTransition = now; c.circleStrokeOpacityTransition = now
            style.addLayer(c)
        }
        RoadSignLayer.setImage(style, "signal-mast", SignalMast(dark: dark))
        let mast = MLNSymbolStyleLayer(identifier: mastID, source: src)
        mast.iconImageName = NSExpression(forConstantValue: "signal-mast")
        mast.iconAnchor = NSExpression(forConstantValue: "bottom")
        mast.iconAllowsOverlap = NSExpression(forConstantValue: true)
        mast.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        mast.iconOpacity = NSExpression(forConstantValue: 0)
        mast.iconOpacityTransition = now
        mast.iconTranslationTransition = now
        style.addLayer(mast)
    }

    /// Once per change of fix or signs. Returns the key of the light now on the mast, which the small signs leave out.
    func update(_ map: MLNMapView, signs: [RoadWarning], fix: LightFix?) -> String? {
        self.map = map
        var speed = fix?.speed_mps
        if fix?.free == true, let v = map.userLocation?.location?.speed, v >= 0 { speed = v }
        let new: LightFocus?
        if let fix { new = tracker.update(signs, traveled_m: fix.traveled_m, speed_mps: speed) } else { tracker = LightFocusTracker(); new = nil }
        let now = CACurrentMediaTime()
        if let new {
            if new.key != focus?.key || goneAt != nil {
                shownAt = now; phaseAt = now
                place(new)
            } else if new.phase != focus?.phase {
                phaseAt = now
            }
            goneAt = nil
            focus = new
            run()
        } else if focus != nil && goneAt == nil {
            goneAt = now
            run()
        }
        return new?.key
    }

    /// A new style (Light/Dark, another look) has empty layers: put the light back.
    func restore() {
        drawn = nil; held = nil  // a new style has its own layers and settings
        if let focus, goneAt == nil { place(focus) }
        draw()
    }

    private func place(_ f: LightFocus) {
        guard let src = map?.style?.source(withIdentifier: Self.sourceID) as? MLNShapeSource else { return }
        let p = MLNPointFeature()
        p.coordinate = CLLocationCoordinate2D(latitude: f.location.latitude, longitude: f.location.longitude)
        src.shape = p
    }

    private func run() {
        guard link == nil else { return draw() }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        l.add(to: .main, forMode: .common)  // keeps moving while the map is being dragged
        link = l
        draw()
    }

    @objc private func tick() { draw() }

    private func stop() { link?.invalidate(); link = nil }

    private func draw() {
        guard let focus, let style = map?.style else { return stop() }
        let now = CACurrentMediaTime(), still = UIAccessibility.isReduceMotionEnabled
        let fading = goneAt != nil  // read now: the last frame of a fade clears `goneAt` below
        let pulse: LightPulse
        if let goneAt {
            // With no frame drawn yet there is nothing to fade: the first instant of an approach is invisible.
            pulse = last?.faded(gone_s: now - goneAt) ?? LightPulse.at(.approach, shown_s: 0, phase_s: 0, still: false)
            if now - goneAt >= LightPulse.fade_s { self.focus = nil; self.goneAt = nil; last = nil; stop() }
        } else {
            pulse = LightPulse.at(focus.phase, shown_s: now - shownAt, phase_s: now - phaseAt, still: still)
            last = pulse
        }
        quiet(!fading && !still && focus.phase == .waiting, style)
        // Only what changed is set: any set makes the map draw again.
        let was = drawn.map { [$0.disc, $0.ripple1, $0.ripple2] }
        for (i, (id, ring)) in zip(Self.ringIDs, [pulse.disc, pulse.ripple1, pulse.ripple2]).enumerated() {
            guard ring != was?[i], let c = style.layer(withIdentifier: id) as? MLNCircleStyleLayer else { continue }
            c.circleRadius = NSExpression(forConstantValue: ring.radius)
            c.circleOpacity = NSExpression(forConstantValue: ring.fill)
            c.circleStrokeWidth = NSExpression(forConstantValue: ring.width)
            c.circleStrokeOpacity = NSExpression(forConstantValue: ring.stroke)
        }
        if pulse.opacity != drawn?.opacity || pulse.drop != drawn?.drop, let mast = style.layer(withIdentifier: Self.mastID) as? MLNSymbolStyleLayer {
            mast.iconOpacity = NSExpression(forConstantValue: pulse.opacity)
            mast.iconTranslation = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: pulse.drop)))
        }
        drawn = pulse
        // Reduce Motion: one still frame, so nothing has to keep ticking.
        if still && goneAt == nil { stop() }
    }

    /// While waiting at the light the map has nothing else to draw, so it should draw only the frames set here, at the slow rate
    /// the breath needs. With the style's transitions on, each set keeps it drawing at 60 fps for the next 300 ms (and label
    /// placement does the same), so both are off until the car pulls away.
    private func quiet(_ on: Bool, _ style: MLNStyle) {
        let fps: Float = on ? 15 : 30
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: on ? fps : 20, maximum: fps, preferred: fps)
        guard on != (held != nil) else { return }
        if on {
            held = style.transition
            style.transition = MLNTransition(duration: 0, delay: 0)
        } else if let was = held {
            style.transition = was
            held = nil
        }
        style.performsPlacementTransitions = !on  // after `transition`: setting that turns these back on
    }
}

/// "Traffic light in 300 ft", under the warning chip while a signal is ahead and the chip is not already showing it.
/// A distance only: OSM has no signal timing, so there is no countdown to green.
struct SignalAheadPill: View {
    var model: RouteModel
    var body: some View {
        if let s = model.signalAhead { LightAhead(warning: s.warning, distance_m: s.distance_m, country: model.country) }
    }
}

/// "Traffic light in 300 ft" as a small pill: something to know about, not the turn.
struct LightAhead: View {
    var warning: RoadWarning
    var distance_m: Double
    var country: String
    var body: some View {
        let imperial = RoadWarningSettings.imperial(country)  // sign style only; distances read like the chip's
        HStack(spacing: 8) {
            WarningSign(warning: warning, us: RoadWarningSettings.usStyle(country), imperial: imperial).frame(width: 26, height: 26)
            Text(distance_m < 15 ? "Traffic light here" : "Traffic light in \(RoutePanel.distance(distance_m))")
                .font(Theme.Text.secondary.monospacedDigit())
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.regularMaterial, in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }
}

extension RouteModel {
    /// Traveled route distance, nil when not navigating.
    private var traveledForSigns: Double? {
        guard navigating, let r = route, let p = progress, !p.arrived else { return nil }
        return max(r.distance_m - p.remaining_m, 0)
    }

    /// The signs to draw on the map now; none in the lane stage or when not navigating.
    var mapSigns: [RoadWarning] {
        if freeDrive && !navigating { return freeSigns }  // free drive: read from the horizon, no route
        guard let t = traveledForSigns, let s = roadWarnings else { return [] }
        return MapSigns.visible(roadWarningList, traveled_m: t, laneStage: s.laneStage)
    }

    /// What the animated light is driven by; nil when there is no drive to animate for (not navigating or in free drive).
    var lightFix: LightFix? {
        if freeDrive && !navigating { return LightFix(free: true) }
        guard let t = traveledForSigns else { return nil }
        return LightFix(traveled_m: t, speed_mps: speechSpeed)
    }

    /// The next traffic light and the distance to it, unless the chip already shows it.
    var signalAhead: (warning: RoadWarning, distance_m: Double)? {
        if freeDrive && !navigating { return freeSignal }
        guard let t = traveledForSigns, let s = roadWarnings else { return nil }
        return MapSigns.nextSignal(roadWarningList, traveled_m: t, laneStage: s.laneStage, chip: s.chip)
    }
}
