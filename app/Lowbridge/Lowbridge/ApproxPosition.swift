import MapLibre
import SwiftUI

/// NAV-17 (US-24): the car while its position is dead-reckoned (a tunnel, an urban canyon): an orange dot on the map and a chip that says
/// so. The system's own location dot stays at the last fix the phone gave, so the estimate is drawn apart from it. A simulated GPX drive
/// (`GPXDrive`) has no system location at all: its position is drawn in blue and the map follows it.
struct PositionMarker: Equatable {
    var coordinate: CLLocationCoordinate2D
    var approximate: Bool
    var follow: Bool
    static func == (a: Self, b: Self) -> Bool {
        a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude && a.approximate == b.approximate && a.follow == b.follow
    }
}

enum ApproxPositionLayer {
    static let sourceID = "approx_position", layerID = "approx_position_layer"

    static func install(_ style: MLNStyle) {
        let src = MLNShapeSource(identifier: sourceID, shape: nil, options: nil)
        style.addSource(src)
        let layer = MLNCircleStyleLayer(identifier: layerID, source: src)
        layer.circleRadius = NSExpression(forConstantValue: 9)
        layer.circleColor = NSExpression(format: "TERNARY(approx == 1, %@, %@)", UIColor.systemOrange, UIColor.systemBlue)
        layer.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
        layer.circleStrokeWidth = NSExpression(forConstantValue: 3)
        style.addLayer(layer)
    }

    static func update(_ map: MLNMapView, _ m: PositionMarker?) {
        guard let src = map.style?.source(withIdentifier: sourceID) as? MLNShapeSource else { return }
        guard let m else { src.shape = nil; return }
        let f = MLNPointFeature()
        f.coordinate = m.coordinate
        f.attributes = ["approx": m.approximate ? 1 : 0]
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
