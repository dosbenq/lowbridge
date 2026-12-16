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
            let sign = WarningSign(warning: w, us: us, imperial: imperial)
                .frame(width: 44, height: 44)
                .padding(4)
                .shadow(color: dark ? .white.opacity(0.55) : .black.opacity(0.35), radius: 2)  // a halo that reads on either map
                .environment(\.colorScheme, dark ? .dark : .light)
            let r = ImageRenderer(content: sign)
            r.scale = 3
            if let img = r.uiImage { style.setImage(img, forName: "sign-" + kind.rawValue) }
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
    }

    /// The signs for this fix (empty clears them).
    static func update(_ style: MLNStyle, signs: [RoadWarning]) {
        guard let src = style.source(withIdentifier: sourceID) as? MLNShapeSource else { return }
        let features: [MLNPointFeature] = signs.map { w in
            let f = MLNPointFeature()
            f.coordinate = CLLocationCoordinate2D(latitude: w.location.latitude, longitude: w.location.longitude)
            f.attributes = ["icon": "sign-" + w.kind.rawValue, "prio": 10 - MapSigns.priority(w.kind)]
            return f
        }
        src.shape = MLNShapeCollectionFeature(shapes: features)
    }
}

/// "Traffic light in 300 ft", under the warning chip while a signal is ahead and the chip is not already showing it.
/// A distance only: OSM has no signal timing, so there is no countdown to green.
struct SignalAheadPill: View {
    var model: RouteModel
    var body: some View {
        if let s = model.signalAhead {
            let imperial = RoadWarningSettings.imperial(model.country)  // sign style only; distances read like the chip's
            HStack(spacing: 8) {
                WarningSign(warning: s.warning, us: RoadWarningSettings.usStyle(model.country), imperial: imperial).frame(width: 26, height: 26)
                Text(s.distance_m < 15 ? "Traffic light now" : "Traffic light in \(RoutePanel.distance(s.distance_m))")
                    .font(Theme.Text.secondary.monospacedDigit())
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.regularMaterial, in: .capsule)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        }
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

    /// The next traffic light and the distance to it, unless the chip already shows it.
    var signalAhead: (warning: RoadWarning, distance_m: Double)? {
        if freeDrive && !navigating { return freeSignal }
        guard let t = traveledForSigns, let s = roadWarnings else { return nil }
        return MapSigns.nextSignal(roadWarningList, traveled_m: t, laneStage: s.laneStage, chip: s.chip)
    }
}
