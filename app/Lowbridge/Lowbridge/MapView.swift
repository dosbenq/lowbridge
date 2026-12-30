import LowbridgeGuidance
import MapLibre
import SwiftUI
import UIKit.UIGestureRecognizerSubclass  // TouchSpy

struct MapView: UIViewRepresentable {
    var look: Look
    var dark: Bool
    var onFrame: ((FrameMeter.Reading) -> Void)?
    var route = RouteOverlay()
    var landmarkStage = Landmarks.Stage.overview  // LB-074, only used with `-landmarks YES`

    /// A route's time, shown on its own stretch of the line while routes are compared.
    struct TimeLabel: Equatable {
        var index: Int, coordinate: CLLocationCoordinate2D, text: String, selected: Bool
        static func == (a: Self, b: Self) -> Bool { a.index == b.index && a.text == b.text && a.selected == b.selected }
    }

    /// What the map shows of the route; `version` changes when line or pins change.
    struct RouteOverlay {
        var line: [CLLocationCoordinate2D] = [], start: CLLocationCoordinate2D?, end: CLLocationCoordinate2D?, stops: [CLLocationCoordinate2D] = []
        var alts: [(index: Int, line: [CLLocationCoordinate2D])] = []  // alternative routes, drawn muted; tap one to choose it
        var times: [TimeLabel] = []
        var signs: [RoadWarning] = []  // LB-099: road signs and lights ahead on the route (empty in the lane stage)
        var country = "US"
        var lightFix: LightFix?  // where the car is, for the animated traffic light (RoadSignLayer.swift)
        var next: Int?  // geometry index of the upcoming maneuver
        var moments: [(coord: CLLocationCoordinate2D, n: Int)] = []  // numbered lane moment pins (LB-072)
        var version = 0
        var camera: CameraCommand?
        var follow: GuidanceProgress?  // navigating: the camera follows this snapped position, heading up
        var facingUnknown = false  // the start of a drive: the marker is a dot until the car has moved (`SetOff`)
        var followUser = false  // free drive (LB-046): the map follows the car's location and heading until the driver pans
        var onFoot = false  // walking: the map follows, but the marker stays a person's arrow, not the car
        var idle = false  // not driving and not walking: the marker is a plain location dot
        var lanes: LaneStageOverlay?  // LB-068: the lane moment the car is in (LaneStageLayers.swift)
        var turnLanes: TurnLaneOverlay?  // lanes at a city turn (TurnLaneLayers.swift)
        var crossing: CrossingCheck?  // a turn to look up in the map tiles for a crossing
        var onCrossing: (String) -> Void = { _ in }
        var recenterTick = 0  // LB-097: bumped by the Recenter button; the camera eases back to follow mode
        var onFreeMode: (Bool) -> Void = { _ in }  // LB-097: the driver moved the map (true) or the camera follows again (false)
        var onLongPress: (CLLocationCoordinate2D) -> Void = { _ in }
        var onTap: (MapTap) -> Void = { _ in }  // NAV-21: a tap on nothing of a route
        var pin: CLLocationCoordinate2D?  // NAV-21: the place the card shows
        var slow: ClosedRange<Double>?  // where a Beginner slows down, as shares of the line's length
        var onChoose: (Int) -> Void = { _ in }
        var onLocation: (CLLocation) -> Void = { _ in }
        var marker: PositionMarker?  // NAV-17: the dead-reckoned position, or a simulated GPX drive's
        var driven_m = 0.0  // metres of the line behind the car, drawn grey
        var trail: [[CLLocationCoordinate2D]] = []  // driven on routes since replaced, grey too
        var pen = PenOverlay()  // PL-1: freehand sketch capture (SketchPen.swift)
        var bottomCover: CGFloat = 0  // the Home sheet's height: the first position fix is centred above it
        var results = ResultPins.Overlay()  // what a search found, as numbered pins
        var onResult: (Int) -> Void = { _ in }
        var parking = ParkingOverlay()  // where to leave the car near the destination (Parking.swift)
        var homeTick = 0  // bumped when Home comes back from a route or a result list: centre on you again
        var carFloor: CGFloat = 0  // guidance: the window y of the bottom of the row over the drive bar; the car stays above it
        /// Nothing on the map to look at but the drive itself: no route or destination, no results, no place.
        var plain: Bool { line.isEmpty && end == nil && results.coords.isEmpty && pin == nil }
        /// A route being looked at before it is driven: it has both ends. (The start is left out while navigating or walking.)
        var preview: Bool { start != nil && end != nil }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(frame: .zero, styleURL: look.url(dark: dark))
        map.delegate = context.coordinator
        map.preferredFramesPerSecond = MLNMapViewPreferredFramesPerSecond(rawValue: 60)
        // As on CarPlay: they showed from behind the drive bar. `Credits.link` is the map's credit, on the map, and
        // Settings > About has every source and MapLibre's licence.
        map.attributionButton.isHidden = true
        map.logoView.isHidden = true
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
        map.compassViewPosition = .topRight  // top-left holds the Driving help button; the menu button sits above the compass
        map.compassViewMargins = CGPoint(x: 14, y: 68)
        map.minimumZoomLevel = 0  // WW-3: the bundled world skeleton lets the map zoom out to the whole globe
        map.maximumZoomLevel = Coordinator.freeMaxZoom
        map.showsUserLocation = true  // the current (simulated) location is the default start
        let spy = TouchSpy(target: nil, action: nil)  // LB-097: a finger on the map holds off the auto-recenter
        spy.onTouch = { [weak c = context.coordinator] down in c?.touch(down: down) }
        map.addGestureRecognizer(spy)
        map.addGestureRecognizer(UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.longPress)))
        map.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap)))
        context.coordinator.key = "\(look)\(dark)"
        context.coordinator.lanes.dark = look == .night || dark
        context.coordinator.turnLanes.dark = look == .night || dark
        context.coordinator.shown = (look, dark)
        context.coordinator.route = route
        context.coordinator.penLayer.setEnabled(route.pen.enabled, map, onStroke: route.pen.onStroke)
        if StreamBench.enabled { StreamBench.shared.attach(map) }  // WW-0
        TrafficMapDriver.shared.attach(map)  // NAV-23
        NotificationCenter.default.addObserver(forName: VehicleMarkerSettings.changed, object: nil, queue: .main) { [weak map] _ in
            if let map, let style = map.style { ApproxPositionLayer.registerImages(map, style) }  // the marker the driver chose
        }
        // WW-2: a new map version, or the cache was cleared: build the style again so MapLibre asks for the tiles afresh.
        NotificationCenter.default.addObserver(forName: TileSource.changed, object: nil, queue: .main) { [weak map, weak c = context.coordinator] _ in
            guard let map, let c, let s = c.shown else { return }
            c.restyle(map, s.look, s.dark)
        }
        if TileCache.enabled {  // WW-18: the remote file changed under the cached ranges, which were dropped: read it afresh
            NotificationCenter.default.addObserver(forName: TileCache.invalidated, object: nil, queue: .main) { [weak map] _ in map?.reloadStyle(nil) }
        }
        context.coordinator.night = look == .night || dark
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        let c = context.coordinator
        c.onFrame = onFrame
        c.night = look == .night || dark
        if c.bench == nil { c.landmarks?.stage = Landmarks.pinnedStage ?? landmarkStage }
        c.landmarks?.dark = c.night
        let old = c.route
        c.route = route
        if old.version != route.version || old.times != route.times || old.driven_m != route.driven_m || old.trail.count != route.trail.count, let style = map.style { c.drawRoute(style) }
        if old.results.version != route.results.version, let style = map.style { ResultPins.draw(style, route.results) }
        if old.parking != route.parking, let style = map.style { ParkingLayer.draw(style, route.parking, dark: c.night) }
        if let i = route.results.selected, i != old.results.selected, route.results.coords.indices.contains(i) { c.reveal(map, route.results.coords[i]) }
        if c.turnLanes.update(map, route.turnLanes), let style = map.style { c.drawRoute(style) }  // before the lane stage, which fades the same turn arrow out
        c.lanes.update(map, route.lanes)
        if route.lanes != old.lanes { c.turnLanes.keepArrowHidden(map) }
        if route.recenterTick != old.recenterTick { c.recenter(map) }
        if let p = route.follow {
            if p != old.follow { c.follow(map, p); c.lookForCrossing(map) }
            else if abs(route.carFloor - old.carFloor) > 1 { c.follow(map, p, ease: 0.25) }  // the drive bar grew or shrank
        } else if old.follow != nil { c.unfollow(map) }
        c.penLayer.setEnabled(route.pen.enabled, map, onStroke: route.pen.onStroke)
        if old.pen.version != route.pen.version, let style = map.style { c.penLayer.draw(style, route.pen) }
        let signsChanged = route.signs.map(\.id) != old.signs.map(\.id)
        if signsChanged || route.lightFix != old.lightFix { c.moveLights(map, redrawSigns: signsChanged) }
        if route.marker != old.marker { ApproxPositionLayer.update(map, route.marker) }  // NAV-17
        if route.homeTick != old.homeTick { c.centred = false }
        c.centreOnUser(map)
        // Free drive with the Home sheet up: the followed car sits in the part of the map the sheet leaves free, not under it.
        // Set before tracking starts below. Guidance sets its own inset, and a route, results or a place do their own framing.
        let cover = route.followUser && !route.onFoot && route.plain ? route.bottomCover : 0
        if route.follow != nil {
            c.freeCover = 0  // guidance has taken the inset over
        } else if cover != c.freeCover {
            c.freeCover = cover
            map.setContentInset(UIEdgeInsets(top: 0, left: 0, bottom: cover, right: 0), animated: false, completionHandler: nil)
        }
        if route.onFoot != old.onFoot { map.compassViewMargins = CGPoint(x: 14, y: route.onFoot ? 120 : 68) }  // below the walk's step card
        VehicleUserLocationView.setDriving(route.followUser && !route.onFoot)  // the car only while driving; an arrow on foot
        VehicleUserLocationView.setGuiding(route.follow != nil || route.marker != nil)  // then the system dot is the small raw-fix dot
        VehicleUserLocationView.setIdle(route.idle, routeStart: route.preview ? route.start : nil)  // off the road: a plain dot
        c.puck?.estimated = route.marker?.approximate == true || UserDefaults.standard.bool(forKey: "debugMarkerEstimated")  // the debug flag shows the estimated look without a real dropout  // an estimated position is drawn orange and dashed, not as sure as a fix
        c.puck?.unsure = route.facingUnknown
        ApproxPositionLayer.setHidden(map, c.puck.map { !$0.isHidden } ?? false)
        if let cam = route.camera, cam != old.camera, route.follow == nil { c.move(map, cam) }
        if route.followUser != old.followUser, route.follow == nil {
            if route.followUser, let here = map.userLocation?.location?.coordinate { map.setCenter(here, zoomLevel: route.onFoot ? 17 : 15.5, animated: false) }
            let tracking = map.userTrackingMode != .none
            map.userTrackingMode = route.followUser ? .followWithCourse : .none
            if !route.followUser && tracking && route.plain { c.centred = false; c.centreOnUser(map) }  // free drive ended: you stay above the sheet
        }
        if c.key != "\(look)\(dark)" {  // swap style only when the look or color scheme actually changes
            c.restyle(map, look, dark)
            if look == .depth && map.camera.pitch < 30 {  // Depth is meant to be seen tilted
                let cam = map.camera
                cam.pitch = 50
                map.setCamera(cam, withDuration: 0.8, animationTimingFunction: nil)
            }
        }
    }

    final class Coordinator: NSObject, MLNMapViewDelegate {
        var key = ""
        var shown: (look: Look, dark: Bool)?
        var onFrame: ((FrameMeter.Reading) -> Void)?
        var route = RouteOverlay()
        private var meter = FrameMeter()
        private var phase = "", benchStarted = false
        private var pinch: PinchBench?, reload: ReloadBench?
        var puck: VehicleMarkerView?
        var freeCover: CGFloat = 0  // the bottom inset free drive set
        static let freeMaxZoom = 19.0, guidanceMaxZoom = 21.0  // the lane camera needs more than 19
        private var lastFix = 0.0
        /// LB-097: follow or free camera. The lane stage camera (LB-068) is part of `follow(_:_:)`, so it stops with it;
        /// anything else that moves the camera on a fix must also ask `camera.follows`.
        private(set) var camera = CameraFollow()
        private var lastProgress: GuidanceProgress?, lastSnapped: CLLocationCoordinate2D?, touching = false, lastTouched = 0.0
        var landmarks: LandmarkLayer?, bench: LandmarkBench?, night = false
        let lanes = LaneStageDriver()
        let turnLanes = TurnLaneDriver()
        @MainActor lazy var lights = SignalLightAnimator()
        var lightKey: String?  // the light on the mast now, left out of the small signs

        lazy var penLayer = PenMapLayer(target: self, action: #selector(pen))
        @objc func pen(_ g: PenGesture) {
            guard let map = g.view as? MLNMapView else { return }
            penLayer.handle(g, map)
        }

        @objc func longPress(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, !route.pen.enabled, let map = g.view as? MLNMapView else { return }
            route.onLongPress(map.convert(g.location(in: map), toCoordinateFrom: map))
        }

        /// A tap on an alternative route line chooses it; any other tap goes to the place card (NAV-21).
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let map = g.view as? MLNMapView, !route.pen.enabled else { return }
            let p = g.location(in: map), box = CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32)
            if let i = map.visibleFeatures(in: box, styleLayerIdentifiers: [ResultPins.layer]).first?.attribute(forKey: "index") as? Int { route.onResult(i); return }
            if let i = map.visibleFeatures(in: box, styleLayerIdentifiers: ["route_time"]).first?.attribute(forKey: "index") as? Int { route.onChoose(i); return }
            if let i = map.visibleFeatures(in: box, styleLayerIdentifiers: ["route_alt"]).first?.attribute(forKey: "index") as? Int { route.onChoose(i); return }
            route.onTap(map.tapTarget(at: p))  // NAV-21: a POI, building or road opens the place card
        }

        /// `-tapAt fx,fy` / `-pressAt fx,fy` (fractions of the map view): the same code as a finger's tap and long-press, once, a few seconds
        /// after the map first loads. For screenshots without a person at the simulator (NAV-21); nothing without the argument.
        private var scripted = false
        private func runScriptedGesture(_ map: MLNMapView) {
            guard !scripted else { return }
            let a = UserDefaults.standard
            func point(_ key: String) -> CGPoint? {
                guard let v = a.string(forKey: key)?.split(separator: ",").compactMap({ Double($0) }), v.count == 2 else { return nil }
                return CGPoint(x: v[0] * map.bounds.width, y: v[1] * map.bounds.height)
            }
            let tap = point("tapAt"), press = point("pressAt")
            guard tap != nil || press != nil else { return }
            scripted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + a.double(forKey: "gestureDelay").clamped(to: 3...120)) { [weak self, weak map] in
                guard let self, let map else { return }
                if let p = tap { self.route.onTap(map.tapTarget(at: p)) }
                if let p = press { self.route.onLongPress(map.convert(p, toCoordinateFrom: map)) }
            }
        }

        func mapView(_ map: MLNMapView, didFinishLoading style: MLNStyle) {  // a look switch reloads the source
            runScriptedGesture(map)
            reportView(map)
            drawRoute(style)
            freeMap = [:]  // a new style starts as the free map
            if puck != nil { setRouteWidth(style, Self.guidingWidth); setDrivingMap(style, !route.onFoot) }
            ResultPins.draw(style, route.results)
            if route.parking.version != 0 { ParkingLayer.draw(style, route.parking, dark: night) }
            lanes.reapply(style)  // LB-068
            turnLanes.reapply(style)
            PenMapLayer.install(style)  // PL-1
            penLayer.draw(style, route.pen)
            RoadSignLayer.install(style, dark: night, us: RoadWarningSettings.usStyle(route.country), imperial: RoadWarningSettings.imperial(route.country))
            RoadSignLayer.update(style, signs: route.signs, focused: lightKey)
            MainActor.assumeIsolated { lights.restore() }
            ApproxPositionLayer.install(map, style)  // NAV-17
            MainActor.assumeIsolated { TrafficMapDriver.shared.styleLoaded(style, dark: night) }  // NAV-23
            landmarks = nil  // the old style took its layer with it
            if Landmarks.enabled && bench == nil { _ = setLandmarks(style, on: true) }
        }

        /// LB-074: adds the landmark layer under the labels (or removes it). Returns the layer when on.
        func setLandmarks(_ style: MLNStyle?, on: Bool) -> LandmarkLayer? {
            guard let style else { return nil }
            if !on {
                if let l = landmarks { style.removeLayer(l) }
                landmarks = nil
                return nil
            }
            if let l = landmarks { return l }
            let l = LandmarkLayer(identifier: Landmarks.layerID)
            l.dark = night
            if bench == nil, let pinned = Landmarks.pinnedStage { l.stage = pinned }
            if let labels = style.layer(withIdentifier: "water_label") { style.insertLayer(l, below: labels) } else { style.addLayer(l) }
            landmarks = l
            return l
        }

        /// A new look or Light/Dark: reload the style; the route is drawn again in didFinishLoading.
        func restyle(_ map: MLNMapView, _ look: Look, _ dark: Bool) {
            key = "\(look)\(dark)"
            shown = (look, dark)
            lanes.dark = look == .night || dark  // LB-068: lane colors, the same rule as Look.url(dark:)
            turnLanes.dark = lanes.dark
            map.styleURL = look.url(dark: dark)
        }

        /// The animated traffic light for this fix; the small signs are redrawn when they changed or another light took the mast.
        func moveLights(_ map: MLNMapView, redrawSigns: Bool) {
            let was = lightKey
            lightKey = MainActor.assumeIsolated { lights.update(map, signs: route.signs, fix: route.lightFix) }
            if redrawSigns || lightKey != was, let style = map.style { RoadSignLayer.update(style, signs: route.signs, focused: lightKey) }
        }

        func drawRoute(_ style: MLNStyle) {
            guard !Look.sampleRoute else { return }
            RouteSource.apply(style, line: route.line, next: route.next, start: route.start, end: route.end, stops: route.stops, alts: route.alts, moments: route.moments, pin: route.pin, slow: route.slow,
                              cut: turnLanes.cut, times: route.times, dark: night, preview: route.preview, driven_m: route.driven_m, trail: route.trail)
        }

        func mapView(_ map: MLNMapView, viewFor annotation: MLNAnnotation) -> MLNAnnotationView? {
            guard annotation is MLNUserLocation else { return nil }
            return VehicleUserLocationView(reuseIdentifier: "vehicle-user-location")
        }

        func mapView(_ mapView: MLNMapView, didUpdate userLocation: MLNUserLocation?) {
            if let l = userLocation?.location { route.onLocation(l) }
            if route.lightFix?.free == true { moveLights(mapView, redrawSigns: false) }  // stopping changes no sign, only the speed
            centreOnUser(mapView)
            resumeTracking(mapView, speed_mps: userLocation?.location?.speed ?? -1)
        }

        /// Free drive and walking follow the location until the driver looks around; then, as during guidance (LB-097), they
        /// follow again once the map has been left alone for a while and the car is moving. Not in free drive while a route
        /// preview, results or a place are up: the map is framing those.
        private func resumeTracking(_ map: MLNMapView, speed_mps: Double) {
            guard route.followUser, route.onFoot || route.plain, route.follow == nil, map.userTrackingMode == .none, !touching,
                  speed_mps >= CameraFollow.movingSpeed_mps, CACurrentMediaTime() - lastTouched >= CameraFollow.autoRecenterAfter else { return }
            map.userTrackingMode = .followWithCourse
        }

        /// A selected result the list or the search bar covers is moved into view; one already in sight stays put.
        func reveal(_ map: MLNMapView, _ c: CLLocationCoordinate2D) {
            guard map.bounds.height > 0 else { return }
            let free = map.bounds.inset(by: UIEdgeInsets(top: 120, left: 30, bottom: map.bounds.height * 0.45, right: 30))
            let p = map.convert(c, toPointTo: map)
            guard !free.contains(p) else { return }
            let centre = CGPoint(x: map.bounds.midX + p.x - free.midX, y: map.bounds.midY + p.y - free.midY)
            map.setCenter(map.convert(centre, toCoordinateFrom: map), animated: true)
        }

        /// Once, at launch: the map comes to where you are, in the part the Home sheet leaves free. Not with `-camera` (tests,
        /// screenshots), not once you have moved the map, and not while a route is on it.
        var centred = false
        func centreOnUser(_ map: MLNMapView) {
            guard !centred, route.bottomCover > 0, map.bounds.height > 0, route.follow == nil, !route.followUser, route.line.isEmpty,
                  UserDefaults.standard.string(forKey: "camera") == nil, let here = map.userLocation?.location?.coordinate,
                  CLLocationCoordinate2DIsValid(here) else { return }
            centred = true
            map.setCenter(here, zoomLevel: 14.5, animated: false)
            let below = CGPoint(x: map.bounds.midX, y: map.bounds.midY + route.bottomCover / 2)
            map.setCenter(map.convert(below, toCoordinateFrom: map), animated: false)
        }

        /// Guidance camera: heading up, tilted, the shown position (`GuidanceProgress.shownPoint`) in the lower third under a fixed puck (MapLibre's
        /// own dot still marks the raw fix, which shows a deviation). Each fix
        /// animates linearly over the time since the last one, so the map moves continuously between fixes.
        func follow(_ map: MLNMapView, _ p: GuidanceProgress, ease: Double? = nil) {
            let now = CACurrentMediaTime()
            let dt = puck == nil ? 0.8 : min(max(now - lastFix, 0.3), 2)
            if ease == nil { lastFix = now }
            lastProgress = p
            var speed = 0.0  // from the snapped movement since the last fix
            if let a = lastSnapped, ease == nil {
                speed = CLLocation(latitude: a.latitude, longitude: a.longitude)
                    .distance(from: CLLocation(latitude: p.shown.latitude, longitude: p.shown.longitude)) / dt
            }
            lastSnapped = p.shown
            if ease == nil {
                if touching { camera.touched(at: now) }
                if camera.tick(now: now, speed_mps: speed) { setFree(false) }  // 15 s without a touch, moving
            }
            if puck == nil {
                let v = VehicleMarkerView(frame: .zero)  // the car or arrow; the camera turns under it, so it always points up
                v.angle = .behind
                v.estimated = route.marker?.approximate == true || UserDefaults.standard.bool(forKey: "debugMarkerEstimated")
                map.addSubview(v)
                puck = v
                map.userTrackingMode = .none
                // while guiding the top belongs to the turn card and the Beginner card under it: the compass sits above the time bar,
                // clear of the speaker, Recenter and the map credits
                map.compassViewPosition = .bottomRight
                map.compassViewMargins = CGPoint(x: 14, y: 230)
                if !route.onFoot { map.compassView.compassVisibility = .hidden }  // the car points up: it lay half behind Report
                map.maximumZoomLevel = Self.guidanceMaxZoom
                if let style = map.style { setRouteWidth(style, Self.guidingWidth); setDrivingMap(style, !route.onFoot) }
                map.setContentInset(UIEdgeInsets(top: map.bounds.height * 0.35, left: 0, bottom: 0, right: 0), animated: false, completionHandler: nil)
            }
            VehicleUserLocationView.setLookingAround(!camera.follows)
            guard camera.follows else { puck?.isHidden = true; return }  // free mode: the map stays where the driver put it
            puck?.isHidden = false
            let (stageAcross, stagePitch) = lanes.camera(dt: dt * 1.05, progress: p, size: map.bounds.size)  // LB-068: toward the low lane camera in the lane stage (only while following, LB-097)
            let view = turnLanes.camera(across: stageAcross, pitch: stagePitch, toStep_m: p.toStep_m, dt: dt * 1.05)
            // At a city turn with lanes the car is drawn lower, so more road shows below the cards: the camera looks that far ahead of it.
            let drop = TurnLanes.drop * view.mix, h = map.bounds.height
            let natural: CGFloat = h * (0.35 + 0.65 / 2 + drop), ahead = TurnLanes.centreAhead_m(share: drop, distance: view.across, pitch: view.pitch)
            // The drive bar pulled up, or a row added to it, takes the bottom of the screen. The car, and the map under it, move
            // up to stay over what stands there (the road's name is under the car, so `carRoom` is measured from its row).
            let floor = route.carFloor > 0 ? map.convert(CGPoint(x: 0, y: route.carFloor), from: nil).y : .infinity
            let y = min(natural, max(floor - Self.carRoom, h * 0.5)), lift = max(natural - y, 0)
            if abs(map.contentInset.bottom - 2 * lift) > 0.5 {  // the camera's centre goes up by what the car does
                map.setContentInset(UIEdgeInsets(top: h * 0.35, left: 0, bottom: 2 * lift, right: 0), animated: false, completionHandler: nil)
            }
            if UITestHooks.enabled { CarSpot.note(map.convert(CGPoint(x: map.bounds.midX, y: y), to: nil).y) }
            if let puck, puck.center != .zero, puck.center.y != y {
                UIView.animate(withDuration: ease ?? dt * 1.05, delay: 0, options: [.curveLinear]) { puck.center = CGPoint(x: map.bounds.midX, y: y) }
            } else {
                puck?.center = CGPoint(x: map.bounds.midX, y: y)
            }
            let turn = p.shownBearing * .pi / 180
            let centre = CLLocationCoordinate2D(latitude: p.shown.latitude + ahead * cos(turn) / 111_195,
                                                longitude: p.shown.longitude + ahead * sin(turn) / (111_195 * cos(p.shown.latitude * .pi / 180)))
            let cam = MLNMapCamera(lookingAtCenter: centre, acrossDistance: view.across, pitch: view.pitch, heading: p.shownBearing)
            if let ease {  // Recenter: ease back to the follow camera
                map.setCamera(cam, withDuration: ease, animationTimingFunction: CAMediaTimingFunction(name: .easeInEaseOut))
            } else {
                map.setCamera(cam, withDuration: dt * 1.05, animationTimingFunction: CAMediaTimingFunction(name: .linear))
            }
        }

        /// From the car's middle down to the bottom of the row under it: half the car and the road's name.
        private static let carRoom: CGFloat = 68

        /// A mapped crossing on the way through the coming turn, found in the tiles on screen, lets the "Look for" line name it.
        func lookForCrossing(_ map: MLNMapView) {
            guard let c = route.crossing, TurnLaneLayers.crosses(map, c.path) else { return }
            let found = route.onCrossing
            DispatchQueue.main.async { found(c.id) }  // from a SwiftUI update: the state change goes to the next turn
        }

        /// While navigating the route line is wider than on the free map (`w(k)` in Looks.swift, times `scale`).
        private static let guidingWidth = 1.35
        private func setRouteWidth(_ style: MLNStyle, _ scale: Double) {
            for (id, k) in [("route_done_casing", 1.3), ("route_done", 1.0), ("route_casing", 1.3), ("route_line", 1.0), ("route_core", 0.25), ("route_slow", 1.0), ("maneuver_casing", 0.68), ("maneuver", 0.5)] {
                guard let l = style.layer(withIdentifier: id) as? MLNLineStyleLayer else { continue }
                let a = k * scale
                l.lineWidth = NSExpression(mglJSONObject: ["interpolate", ["exponential", 1.5], ["zoom"], 8, 4 * a, 13, 7 * a, 17, 16 * a])
            }
        }

        /// What each layer looked like before the driving map (`MapStyle.driving`) changed it.
        private var freeMap: [String: () -> Void] = [:]

        /// Wider roads, bigger street names and fewer small places while a drive is guided.
        private func setDrivingMap(_ style: MLNStyle, _ on: Bool) {
            guard on else {
                for undo in freeMap.values { undo() }
                freeMap = [:]
                return
            }
            for (id, change) in MapStyle.driving where freeMap[id] == nil {
                guard let layer = style.layer(withIdentifier: id) else { continue }
                if let l = layer as? MLNLineStyleLayer, let w = change["line-width"] {
                    let old = l.lineWidth
                    l.lineWidth = NSExpression(mglJSONObject: w)
                    freeMap[id] = { l.lineWidth = old }
                } else if let l = layer as? MLNSymbolStyleLayer, let size = change["text-size"] {
                    let old = l.textFontSize
                    l.textFontSize = NSExpression(mglJSONObject: size)
                    freeMap[id] = { l.textFontSize = old }
                } else if let v = change["visibility"] as? String {
                    let old = layer.isVisible
                    layer.isVisible = v != "none"
                    freeMap[id] = { layer.isVisible = old }
                }
            }
        }

        /// LB-097: the Recenter button.
        func recenter(_ map: MLNMapView) {
            guard camera.recenter() else { return }
            setFree(false)
            if let p = lastProgress { follow(map, p, ease: 0.9) }
        }

        private func setFree(_ free: Bool) {  // from a SwiftUI update: the state change goes to the next turn
            let cb = route.onFreeMode
            DispatchQueue.main.async { cb(free) }
        }

        func touch(down: Bool) {
            touching = down
            lastTouched = CACurrentMediaTime()
            if !down, puck != nil { camera.touched(at: CACurrentMediaTime()) }
        }

        private static let userMoves: MLNCameraChangeReason = [.gesturePan, .gesturePinch, .gestureRotate, .gestureZoomIn, .gestureZoomOut,
                                                               .gestureOneFingerZoom, .gestureTilt]

        /// LB-097: only the driver's own gestures; the camera moves the app makes (follow, fit, fly) carry `.programmatic`.
        func mapView(_ map: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            if !reason.isDisjoint(with: Self.userMoves) { centred = true }  // the map is yours now
            guard puck != nil, !reason.isDisjoint(with: Self.userMoves) else { return }
            if camera.follows { setFree(true) }
            camera.gestureBegan(at: CACurrentMediaTime())
            puck?.isHidden = true
            VehicleUserLocationView.setLookingAround(true)
        }

        /// WW-19: where the map looks, for the "not available here yet" banner (outside the coverage, past z6).
        private func reportView(_ map: MLNMapView) {
            let c = map.centerCoordinate, z = map.zoomLevel
            MainActor.assumeIsolated { WorldCoverage.shared.viewChanged(center: c, zoom: z) }
        }

        func mapViewRegionIsChanging(_ map: MLNMapView) { reportView(map) }

        func mapView(_ map: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            reportView(map)
            if !reason.isDisjoint(with: Self.userMoves) { MainActor.assumeIsolated { TrafficMapDriver.shared.touched() } }  // NAV-23: the driver moved the map: look for traffic there
            guard puck != nil, !reason.isDisjoint(with: Self.userMoves) else { return }
            camera.gestureEnded(at: CACurrentMediaTime())
        }

        func unfollow(_ map: MLNMapView) {
            if !camera.follows { setFree(false) }
            camera.reset(); lastProgress = nil; lastSnapped = nil
            VehicleUserLocationView.setLookingAround(false)
            puck?.removeFromSuperview(); puck = nil
            map.compassViewPosition = .topRight
            map.compassViewMargins = CGPoint(x: 14, y: 68)
            map.compassView.compassVisibility = .adaptive
            map.maximumZoomLevel = Self.freeMaxZoom
            if let style = map.style { setRouteWidth(style, 1); setDrivingMap(style, false) }
            map.setContentInset(.zero, animated: false, completionHandler: nil)
            let cam = map.camera; cam.pitch = 0; cam.heading = 0
            map.setCamera(cam, animated: false)
        }

        /// Fits the coordinates between the search bar and the route panel (one coordinate: zooms in on it).
        func move(_ map: MLNMapView, _ cam: CameraCommand) {
            guard let first = cam.coords.first else { return }
            if cam.flySeconds > 0 {
                let to = MLNMapCamera(lookingAtCenter: first, altitude: 2500, pitch: 45, heading: 180)
                map.setCamera(to, withDuration: cam.flySeconds, animationTimingFunction: CAMediaTimingFunction(name: .linear))
                return
            }
            if let z = cam.zoom { map.setCenter(first, zoomLevel: z, animated: true); return }
            var (s, w, n, e) = (first.latitude, first.longitude, first.latitude, first.longitude)
            for c in cam.coords { s = min(s, c.latitude); n = max(n, c.latitude); w = min(w, c.longitude); e = max(e, c.longitude) }
            let pad = 0.0025  // a single point ends up around zoom 16
            let bounds = MLNCoordinateBounds(sw: .init(latitude: s - pad, longitude: w - pad), ne: .init(latitude: n + pad, longitude: e + pad))
            let insets = UIEdgeInsets(top: 120, left: 40, bottom: cam.bottom.map { $0 + 20 } ?? map.bounds.height * 0.45 + 20, right: 40)
            let uiTest = UITestHooks.enabled, coords = cam.coords
            map.setVisibleCoordinateBounds(bounds, edgePadding: insets, animated: true) { [weak map] in
                guard uiTest, let map else { return }  // NAV-22: tests ask whether every point is inside the part of the map the panel leaves free
                let free = map.bounds.inset(by: insets).insetBy(dx: -2, dy: -2)
                let ok = coords.allSatisfy { free.contains(map.convert($0, toPointTo: map)) }
                Task { @MainActor in RouteModel.shared.previewFits = ok }
            }
        }

        func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
            let now = CACurrentMediaTime()
            pinch?.frame(now)
            if StreamBench.enabled { StreamBench.shared.frame(now) }
            bench?.mapFrames += 1
            guard let reading = meter.tick(now) else { return }
            onFrame?(reading)
            if !phase.isEmpty { print("BENCH \(key) \(phase) \(reading.fps) \(Int(reading.worstMs.rounded())) \(reading.slow)") }
        }

        /// Logged when the view is fully drawn: screenshot scripts wait for this line.
        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            if fullyRendered { print("RENDERED \(key)") }
            if StreamBench.enabled { StreamBench.shared.rendered(fully: fullyRendered) }
            if fullyRendered && !benchStarted && ProcessInfo.processInfo.arguments.contains("-bench") {
                benchStarted = true
                bench(mapView)
            }
            if fullyRendered && bench == nil && LandmarkBench.requested {
                let b = LandmarkBench(map: mapView) { [weak self, weak mapView] on, _ in self?.setLandmarks(mapView?.style, on: on) }
                bench = b
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { b.start() }  // let the first tiles settle
            }
            if fullyRendered && pinch == nil && PinchBench.enabled {  // after the graph load at launch has settled
                let b = PinchBench(map: mapView, look: key)
                pinch = b
                DispatchQueue.main.asyncAfter(deadline: .now() + PinchBench.delay) { b.start() }
            }
            if fullyRendered && reload == nil && ReloadBench.enabled, let shown {
                let b = ReloadBench(map: mapView, look: shown.look, dark: shown.dark) { [weak self, weak mapView] look, dark in
                    if let self, let mapView { self.restyle(mapView, look, dark) }
                }
                reload = b
                DispatchQueue.main.asyncAfter(deadline: .now() + PinchBench.delay) { b.start() }
            }
        }

        func mapViewDidBecomeIdle(_ mapView: MLNMapView) {
            pinch?.idle(); reload?.idle()
            if StreamBench.enabled { StreamBench.shared.idle() }
        }

        func mapView(_ mapView: MLNMapView, tileDidTriggerAction operation: MLNTileOperation, x: Int, y: Int, z: Int,
                     wrap: Int, overscaledZ: Int, sourceID: String) {
            pinch?.tile(operation, x: x, y: y, z: z, overscaledZ: overscaledZ)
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

/// Reports fingers on the map without taking part in any gesture (LB-097).
final class TouchSpy: UIGestureRecognizer {
    var onTouch: (Bool) -> Void = { _ in }
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
    }
    // It only watches. Without these, the map's pan or pinch taking over would drop it mid-touch, the lift would never
    // arrive, and the map would think the finger was still down and never follow the car again.
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { onTouch(true) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches, event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches, event) }
    private func lifted(_ touches: Set<UITouch>, _ event: UIEvent) {
        guard (event.touches(for: self) ?? []).subtracting(touches).allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) else { return }
        onTouch(false)
        state = .failed  // done with this touch; UIKit resets it for the next
    }
}

/// Returns the map to the follow camera after the driver looked around (LB-097). 44 pt tall at least, Theme tokens.
struct RecenterButton: View {
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Label("Recenter", systemImage: "location.fill")
                .font(Theme.Text.cue)
                .foregroundStyle(Theme.go.color)
                .padding(.horizontal, 14)
                .frame(minHeight: Theme.Size.minTap)
                .background(.regularMaterial, in: .capsule)
        }
        .accessibilityIdentifier("recenter-button")
        .accessibilityHint("Returns the map to your position and heading")
    }
}

private extension Double {
    func clamped(to r: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self == 0 ? 8 : self, r.lowerBound), r.upperBound) }
}

/// Where guidance has put the car on the screen, for the UI tests (`uiStatus`): its middle, in the window's points.
@MainActor @Observable final class CarSpot {
    static let shared = CarSpot()
    private(set) var y = 0

    /// Told from a view update, so the change waits for the next turn.
    nonisolated static func note(_ y: CGFloat) {
        let y = Int(y)
        DispatchQueue.main.async { MainActor.assumeIsolated { if shared.y != y { shared.y = y } } }
    }
}
