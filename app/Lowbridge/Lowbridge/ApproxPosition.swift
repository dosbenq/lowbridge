import MapLibre
import SwiftUI

/// NAV-17 (US-24): the car while its position is dead-reckoned (a tunnel, an urban canyon): an orange dot on the map and a chip that says
/// so. The system's own location dot stays at the last fix the phone gave, so the estimate is drawn apart from it. A simulated GPX drive
/// (`GPXDrive`) has no system location at all: its position is drawn in blue and the map follows it.
struct PositionMarker: Equatable {
    var coordinate: CLLocationCoordinate2D
    var approximate: Bool
    var follow: Bool
    var heading: Double?  // the course the car is going, degrees clockwise from north
    static func == (a: Self, b: Self) -> Bool {
        a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude && a.approximate == b.approximate && a.follow == b.follow && a.heading == b.heading
    }
}

enum ApproxPositionLayer {
    static let sourceID = "approx_position", layerID = "approx_position_layer"
    private static let sure = "vehicle-marker", estimate = "vehicle-marker-estimate"

    static func install(_ map: MLNMapView, _ style: MLNStyle) {
        let src = MLNShapeSource(identifier: sourceID, shape: nil, options: nil)
        style.addSource(src)
        registerImages(map, style)
        let layer = MLNSymbolStyleLayer(identifier: layerID, source: src)
        layer.iconImageName = NSExpression(format: "TERNARY(approx == 1, %@, %@)", estimate, sure)
        layer.iconRotation = NSExpression(forKeyPath: "heading")
        layer.iconRotationAlignment = NSExpression(forConstantValue: "map")
        layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
        layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
        style.addLayer(layer)
    }

    /// The marker the driver chose, as the two images the layer picks from (a fix, an estimate).
    static func registerImages(_ map: MLNMapView, _ style: MLNStyle) {
        let ring = Theme.puckRing.ui.resolvedColor(with: map.traitCollection)
        for (name, est) in [(sure, false), (estimate, true)] {
            style.setImage(VehicleGlyph.image(kind: VehicleMarkerSettings.kind, color: VehicleMarkerSettings.color, angle: .above, ring: ring, estimated: est), forName: name)
        }
    }

    /// Hidden while the fixed marker is on the screen: that one is already the car, and turns orange itself.
    static func setHidden(_ map: MLNMapView, _ hidden: Bool) {
        guard let l = map.style?.layer(withIdentifier: layerID), l.isVisible == hidden else { return }
        l.isVisible = !hidden
    }

    static func update(_ map: MLNMapView, _ m: PositionMarker?) {
        guard let src = map.style?.source(withIdentifier: sourceID) as? MLNShapeSource else { return }
        guard let m else { src.shape = nil; return }
        let f = MLNPointFeature()
        f.coordinate = m.coordinate
        f.attributes = ["approx": m.approximate ? 1 : 0, "heading": m.heading ?? 0]
        src.shape = f
        if m.follow { map.setCenter(m.coordinate, zoomLevel: max(map.zoomLevel, 14.5), animated: false) }
    }
}

/// "Approximate position": under the search bar while the car is dead-reckoned.
struct ApproxPositionChip: View {
    var model: RouteModel
    var body: some View {
        if model.approximatePosition != nil {
            Label("Approximate position", systemImage: "location.slash")
                .font(Theme.Text.minimum.bold())
                .padding(.horizontal, 12).frame(minHeight: Theme.Size.minTap)
                .background(.regularMaterial, in: .capsule)
                .accessibilityIdentifier("approximate-position-chip")
                .transition(.opacity)
        }
    }
}
