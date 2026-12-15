import MapLibre
import SwiftUI

struct MapView: UIViewRepresentable {
    var dark: Bool
    var onFrame: ((FrameMeter.Reading) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: MapStyle.url(dark: dark))
        map.delegate = context.coordinator
        map.preferredFramesPerSecond = MLNMapViewPreferredFramesPerSecond(rawValue: 60)
        // Start over the Triangle; `-camera lat,lon,zoom` overrides it (repeatable fps runs, screenshots).
        let cam = UserDefaults.standard.string(forKey: "camera")?.split(separator: ",").compactMap { Double($0) } ?? []
        let (lat, lon, z) = cam.count == 3 ? (cam[0], cam[1], cam[2]) : (35.85, -78.75, 9)
        map.setCenter(CLLocationCoordinate2D(latitude: lat, longitude: lon), zoomLevel: z, animated: false)
        map.minimumZoomLevel = 5
        map.maximumZoomLevel = 19
        context.coordinator.dark = dark
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        c.onFrame = onFrame
        if c.dark != dark {  // swap style only when the color scheme actually changes
            c.dark = dark
            map.styleURL = MapStyle.url(dark: dark)
        }
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var dark = false
        var onFrame: ((FrameMeter.Reading) -> Void)?
        private var meter = FrameMeter()

        func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
            guard let onFrame, let reading = meter.tick(CACurrentMediaTime()) else { return }
            onFrame(reading)
        }
    }
}

/// Counts frames the renderer finished in each one-second window while the map is moving.
struct FrameMeter {
    struct Reading {
        var fps = 0, worstMs = 0.0, slow = 0
        var text: String { "\(fps) fps · worst \(Int(worstMs.rounded())) ms · >25ms \(slow)" }
    }
    private var start = 0.0, last = 0.0, frames = 0, worst = 0.0, slow = 0

    mutating func tick(_ now: Double) -> Reading? {
        if now - last > 0.25 { start = now; frames = 0; worst = 0; slow = 0 }  // idle gap: new window
        else {
            let dt = now - last
            frames += 1; worst = max(worst, dt); if dt > 0.025 { slow += 1 }
        }
        last = now
        guard now - start >= 1 else { return nil }
        defer { start = now; frames = 0; worst = 0; slow = 0 }
        return Reading(fps: Int((Double(frames) / (now - start)).rounded()), worstMs: worst * 1000, slow: slow)
    }
}
