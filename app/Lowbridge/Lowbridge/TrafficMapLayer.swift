import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import MapLibre
import Observation
import SwiftUI
import UIKit

/// NAV-23 (US-21): live traffic on the map. The tiles are the ones rerouting uses (TomTom Orbis flow, the owner's own key, one
/// in-memory cache in `TrafficFeed.live`); which tiles, when, and what to draw is `TrafficMapStore` (LowbridgeGuidance, tested there).
/// This file draws its GeoJSON as line layers above the roads and the route, and runs the passes: every 5 s while the app is in
/// the foreground, a second after the driver stops moving the map, and right after rerouting refreshed its tiles. No key (or live
/// traffic off): no layer, no toggle, no request. Nothing is written to disk.
enum TrafficMapLayer {
    static let sourceID = "traffic_map", classes: [TrafficClass] = [.slow, .heavy, .stopped]

    /// Adds the source and layers to a freshly loaded style (a look or Light/Dark switch reloads it). They sit above the route's
    /// glow, casing and line (so jams show on the route itself, narrower than it) and under the maneuver arrow and the labels.
    static func install(_ style: MLNStyle, dark: Bool, shape: MLNShape?) {
        let src = MLNShapeSource(identifier: sourceID, shape: shape, options: nil)
        style.addSource(src)
        func color(_ t: Theme.Token) -> UIColor { t.ui.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)) }
        func zoomStops(_ k: Double) -> NSExpression {
            NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'exponential', 1.5, %@)",
                         [12.0: 1.1 * k, 15.0: 2.6 * k, 17.0: 5.5 * k, 19.0: 10 * k])
        }
        func layer(_ id: String, _ c: TrafficClass, _ color: UIColor, width k: Double, dash: [Double]? = nil) -> MLNLineStyleLayer {
            let l = MLNLineStyleLayer(identifier: id, source: src)
            l.predicate = NSPredicate(format: "c == %d", c.rawValue)
            l.lineColor = NSExpression(forConstantValue: color)
            l.lineWidth = zoomStops(k)
            l.lineCap = NSExpression(forConstantValue: dash == nil ? "round" : "butt")
            l.lineJoin = NSExpression(forConstantValue: "round")
            // Both directions of a road are drawn: the line sits to the right of its travel direction (US driving).
            l.lineOffset = NSExpression(format: "mgl_interpolate:withCurveType:parameters:stops:($zoomLevel, 'linear', nil, %@)",
                                        [12.0: 0.9 * k, 15.0: 2.2 * k, 17.0: 4.5 * k, 19.0: 8 * k])
            if let dash { l.lineDashPattern = NSExpression(forConstantValue: dash.map { NSNumber(value: $0) }) }
            return l
        }
        let ls: [MLNLineStyleLayer] = [
            layer("traffic_map_slow", .slow, color(Theme.trafficSlow), width: 0.85),
            layer("traffic_map_heavy", .heavy, color(Theme.trafficHeavy), width: 1.0),
            layer("traffic_map_stopped", .stopped, color(Theme.trafficStopped), width: 1.2),
            layer("traffic_map_closed", .closed, color(Theme.trafficClosed), width: 1.3),
            layer("traffic_map_closed_dash", .closed, color(Theme.trafficClosedDash), width: 0.7, dash: [1.5, 1.5]),
        ]
        let anchor = style.layer(withIdentifier: "maneuver_casing") ?? style.layer(withIdentifier: "maneuver_arrow")
        for l in ls { if let anchor { style.insertLayer(l, below: anchor) } else { style.addLayer(l) } }
    }

    static func update(_ style: MLNStyle, shape: MLNShape?) {
        (style.source(withIdentifier: sourceID) as? MLNShapeSource)?.shape = shape
    }
}

/// Runs the passes and holds what the controls show. One per app; the map attaches itself.
@MainActor @Observable final class TrafficMapDriver {
    static let shared = TrafficMapDriver()
    static let enabledKey = "trafficMap"

    /// The toggle (on by default; `-trafficMap NO` at launch). Only matters when a key (or the fixture) makes the layer available.
    var enabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey); refreshAvailability(); if enabled { touched() } }
    }
    /// A key is saved and live traffic is on (or the fixture): the layer and its toggle exist. Re-read when About closes.
    private(set) var available = TrafficFeed.activeKey != nil
    private(set) var newest: Date?       // when the newest tile on the map was fetched
    private(set) var zoomedOut = false   // the layer starts at map zoom 12
    private(set) var paused = false      // the hourly cap held fetches back
    private(set) var drawn = 0
    var visible: Bool { available && enabled }

    @ObservationIgnored let store = TrafficMapStore()
    @ObservationIgnored private weak var map: MLNMapView?
    @ObservationIgnored private var shape: MLNShape?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var lastTouch = Date.distantPast
    @ObservationIgnored private var previous: (center: CLLocationCoordinate2D, user: CLLocationCoordinate2D?)?
    @ObservationIgnored private var night = false

    func refreshAvailability() {
        available = TrafficFeed.activeKey != nil
        if !visible {
            Task { await store.clear() }
            shape = nil; drawn = 0; newest = nil
            if let style = map?.style { TrafficMapLayer.update(style, shape: nil) }
        } else { touched() }
    }

    /// The map this driver draws on. The 5 s pass runs while the app is in the foreground.
    func attach(_ map: MLNMapView) {
        self.map = map
        guard loop == nil else { return }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.touched() }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.evaluate(peekOnly: false)
            }
        }
    }

    /// A style (re)loaded: add the layers; the next pass draws again what is still within max-age (no request for tiles still held).
    func styleLoaded(_ style: MLNStyle, dark: Bool) {
        night = dark
        TrafficMapLayer.install(style, dark: dark, shape: nil)  // what was drawn may have expired: the next pass draws what is still valid
        shape = nil
        Task { await store.forceRedraw() }
        touched()
    }

    /// The driver moved the map, or the app came back, or the layer was switched on: ask for what is missing in a second.
    func touched() {
        lastTouch = Date()
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.evaluate(peekOnly: false) }
        }
    }

    /// Rerouting just refreshed its corridor tiles: draw those that are in view from memory, no request.
    func routeTilesRefreshed() { evaluate(peekOnly: true) }

    private func evaluate(peekOnly: Bool) {
        guard visible, !busy, let map, UIApplication.shared.applicationState != .background else { return }
        let c = map.centerCoordinate, u = map.userLocation?.location?.coordinate
        let b = map.visibleCoordinateBounds
        let view = TrafficMapView(south: b.sw.latitude, west: b.sw.longitude, north: b.ne.latitude, east: b.ne.longitude,
                                  lat: c.latitude, lon: c.longitude, zoom: map.zoomLevel)
        func far(_ a: CLLocationCoordinate2D?, _ b: CLLocationCoordinate2D?, _ m: Double) -> Bool {
            guard let a, let b else { return a != nil || b != nil }
            return CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude)) >= m
        }
        // Active (the only time anything is asked for): the driver touched the map in the last two minutes, or a route is active and the car has not been
        // still for 10 minutes (a jam), or the car is moving (GPS speed
        // of 0.8 m/s or more, or the map's centre or the position moved 8 m since the last pass, 5 s ago). Parked and untouched: nothing is
        // requested and the lines run out at their max-age.
        let speed = map.userLocation?.location?.speed ?? -1
        let moving = speed >= 0.8 || previous.map { far($0.center, c, 8) || far($0.user, u, 8) } ?? false
        previous = (c, u)
        let active = moving || RouteModel.shared.trafficActive || Date().timeIntervalSince(lastTouch) < 120  // an active route that has not been still for 10 min counts as moving (NAV-23b)
        if let fx = TrafficFeed.fixture, fx.spec.map, view.zoom >= 12 {
            let area = TrafficMapFixture.pieces(map)
            if area.isEmpty { return }  // the roads have not drawn yet: wait, or the first tiles would be served empty
            fx.setArea(area)
        }
        busy = true
        Task { [weak self] in
            let frame = await self?.store.update(live: TrafficFeed.live, key: TrafficFeed.activeKey, view: view, active: active, peekOnly: peekOnly)
            guard let self, let frame else { return }
            busy = false
            guard visible else { return }
            if frame.changed {
                let shape = frame.hidden ? nil : try? MLNShape(data: frame.geojson, encoding: String.Encoding.utf8.rawValue)
                self.shape = shape
                if let style = map.style { TrafficMapLayer.update(style, shape: shape) }
            }
            zoomedOut = frame.hidden; paused = frame.paused; drawn = frame.segments
            newest = frame.newest.map { Date(timeIntervalSince1970: $0) }
            if frame.sent > 0 || peekOnly { NSLog("TRAFFIC_MAP %@ tiles %d lines %d sent %d%@", peekOnly ? "peek" : "pass", frame.tiles, frame.segments, frame.sent, frame.paused ? " (hourly cap)" : "") }
        }
    }
}
