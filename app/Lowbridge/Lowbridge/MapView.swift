import MapLibre
import SwiftUI

struct MapView: UIViewRepresentable {
    var look: Look
    var dark: Bool
    var onFrame: ((FrameMeter.Reading) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: look.url(dark: dark))
        map.delegate = context.coordinator
        map.preferredFramesPerSecond = MLNMapViewPreferredFramesPerSecond(rawValue: 60)
        // Start over the Triangle; `-camera lat,lon,zoom[,pitch,bearing]` overrides it (fps runs, screenshots).
        let cam = UserDefaults.standard.string(forKey: "camera")?.split(separator: ",").compactMap { Double($0) } ?? []
        let (lat, lon, z) = cam.count >= 3 ? (cam[0], cam[1], cam[2]) : (35.85, -78.75, 9)
        map.setCenter(CLLocationCoordinate2D(latitude: lat, longitude: lon), zoomLevel: z, animated: false)
        if cam.count >= 4 {  // MLNMapCamera altitude depends on the view size, so tilt once the map has a frame
            DispatchQueue.main.async {
                map.setCenter(CLLocationCoordinate2D(latitude: lat, longitude: lon), zoomLevel: z,
                              direction: cam.count >= 5 ? cam[4] : 0, animated: false)
                let c = map.camera
                c.pitch = cam[3]
                map.setCamera(c, animated: false)
            }
        }
        map.compassViewPosition = .topLeft  // top-right holds the info button and look picker
        map.compassViewMargins = CGPoint(x: 12, y: 44)
        map.minimumZoomLevel = 5
        map.maximumZoomLevel = 19
        context.coordinator.key = "\(look)\(dark)"
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        c.onFrame = onFrame
        if c.key != "\(look)\(dark)" {  // swap style only when the look or color scheme actually changes
            c.key = "\(look)\(dark)"
            map.styleURL = look.url(dark: dark)
            if look == .depth && map.camera.pitch < 30 {  // Depth is meant to be seen tilted
                let cam = map.camera
                cam.pitch = 50
                map.setCamera(cam, withDuration: 0.8, animationTimingFunction: nil)
            }
        }
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var key = ""
        var onFrame: ((FrameMeter.Reading) -> Void)?
        private var meter = FrameMeter()
        private var phase = "", benchStarted = false

        func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
            guard let reading = meter.tick(CACurrentMediaTime()) else { return }
            onFrame?(reading)
            if !phase.isEmpty { print("BENCH \(key) \(phase) \(reading.fps) \(Int(reading.worstMs.rounded())) \(reading.slow)") }
        }

        /// Logged when the view is fully drawn: screenshot scripts wait for this line.
        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            if fullyRendered { print("RENDERED \(key)") }
            if fullyRendered && !benchStarted && ProcessInfo.processInfo.arguments.contains("-bench") {
                benchStarted = true
                bench(mapView)
            }
        }

        /// `-bench`: scripted pan, zoom in 2 levels, then pitch to 60° and turn (4 s each), one log line per second.
        private func bench(_ map: MLNMapView) {
            func step(_ name: String, _ f: @escaping (MLNMapCamera) -> Void, then next: @escaping () -> Void) {
                let cam = map.camera
                f(cam)
                phase = name
                map.setCamera(cam, withDuration: 4, animationTimingFunction: CAMediaTimingFunction(name: .linear)) {
                    next()
                }
            }
            let c = map.centerCoordinate
            step("pan", { $0.centerCoordinate = CLLocationCoordinate2D(latitude: c.latitude + 0.01, longitude: c.longitude + 0.02) }) {
                step("zoom", { $0.altitude /= 4 }) {
                    step("pitch", { $0.pitch = 60; $0.heading = 90 }) {
                        self.phase = ""
                        print("BENCH done")
                    }
                }
            }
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
