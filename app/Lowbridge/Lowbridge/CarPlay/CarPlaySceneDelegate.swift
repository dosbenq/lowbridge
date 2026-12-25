import CarPlay
import LowbridgeEngine
import LowbridgeTripPlanner
import MapKit
import Observation

/// CarPlay navigation scene (Info.plist `CPTemplateApplicationSceneSessionRoleApplication`). Shows the map with
/// the route picked on the phone (or by `-route`), a trip preview with estimates, and guidance after Go.
/// Runs only with the `com.apple.developer.carplay-maps` entitlement: see results/m3/LB-032.md.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPMapTemplateDelegate {
    private var interface: CPInterfaceController?
    private var window: CPWindow?
    private let mapVC = CarMapViewController()
    private let template = CPMapTemplate()
    private var model: RouteModel { .shared }
    private var trip: CPTrip?
    private var guidance: GuidanceAdapter?
    private var guidedRoute = -1  // `model.routeID` the adapter was built from
    private var shownVersion = -1
    private var voiceTemplate: CPVoiceControlTemplate?  // LB-065

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didConnect interface: CPInterfaceController, to window: CPWindow) {
        self.interface = interface
        self.window = window
        window.rootViewController = mapVC
        mapVC.loadViewIfNeeded()  // the map must exist before the first route is shown
        template.mapDelegate = self
        template.mapButtons = [button("plus.magnifyingglass") { $0.mapVC.zoom(by: 1) },
                               button("minus.magnifyingglass") { $0.mapVC.zoom(by: -1) }]
        template.trailingNavigationBarButtons = [CPBarButton(title: "Overview") { [weak self] _ in self?.mapVC.overview() },
                                                 CPBarButton(title: "Voice") { [weak self] _ in self?.startVoice() }]  // LB-065
        interface.setRootTemplate(template, animated: false, completion: nil)
        model.onProgress = { [weak self] p in self?.guide(p) }
        observe()
        Task { await model.loadOnce() }  // CarPlay can start without the phone UI
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene, didDisconnect interface: CPInterfaceController, from window: CPWindow) {
        guidance?.session.cancelTrip()
        model.onProgress = nil
        (self.interface, self.window, guidance, trip) = (nil, nil, nil, nil)
    }

    private func button(_ symbol: String, _ action: @escaping (CarPlaySceneDelegate) -> Void) -> CPMapButton {
        let b = CPMapButton { [weak self] _ in if let self { action(self) } }
        b.image = UIImage(systemName: symbol)
        return b
    }

    /// Redraws and re-previews whenever the shared route changes.
    private func observe() {
        withObservationTracking { _ = (model.overlayVersion, model.navigating) } onChange: { [weak self] in
            Task { @MainActor in self?.routeChanged(); self?.observe() }
        }
        routeChanged()
    }

    private func routeChanged() {
        guard interface != nil else { return }
        syncGuidance()
        guard model.overlayVersion != shownVersion else { return }
        shownVersion = model.overlayVersion
        mapVC.show(line: model.line, next: model.nextManeuverIndex, start: model.origin, end: model.destination)
        guard guidance == nil else { return }  // a reroute during guidance reaches `guide` with the next fix
        template.hideTripPreviews()
        guard let r = model.route, let o = model.origin, let d = model.destination else { trip = nil; return }
        let trip = Self.trip(r, from: o, to: d, name: model.destinationName)
        self.trip = trip
        template.showTripPreviews([trip], textConfiguration: CPTripPreviewTextConfiguration(startButtonTitle: "Go", additionalRoutesButtonTitle: nil, overviewButtonTitle: nil))
        template.updateEstimates(GuidanceAdapter.estimates(r.distance_m, r.duration_s), for: trip)
        mapVC.overview()
    }

    static func trip(_ r: Route, from o: CLLocationCoordinate2D, to d: CLLocationCoordinate2D, name: String?) -> CPTrip {
        let dest = MKMapItem(placemark: MKPlacemark(coordinate: d))
        dest.name = name ?? "Dropped pin"
        let longest = r.maneuvers.filter { !$0.ref.isEmpty || !$0.street_name.isEmpty }.max { $0.distance_m < $1.distance_m }
        let via = longest.map { "Via " + ($0.ref.isEmpty ? $0.street_name : $0.ref) }
        let notes = r.warnings.isEmpty ? ["Lowbridge route"] : r.warnings.map(\.message)
        let choice = CPRouteChoice(summaryVariants: [via ?? "Lowbridge route"], additionalInformationVariants: notes,
                                   selectionSummaryVariants: [via ?? ""])
        return CPTrip(origin: MKMapItem(placemark: MKPlacemark(coordinate: o)), destination: dest, routeChoices: [choice])
    }

    // MARK: voice trip planner (LB-065)
    // The same VoicePlanner as the phone: the microphone and speech run in the app (on the iPhone); the car shows the voice control
    // template while it listens and plans, then the engine's one-sentence read-back as an alert with Go. Not tested in a car or the
    // CarPlay simulator yet (needs the CarPlay entitlement): see results/m7/LB-065.md.

    private func startVoice() {
        guard let interface else { return }
        let listening = CPVoiceControlState(identifier: "listening", titleVariants: ["Listening"], image: UIImage(systemName: "waveform"), repeats: true)
        let working = CPVoiceControlState(identifier: "working", titleVariants: ["Planning your trip"], image: UIImage(systemName: "ellipsis"), repeats: false)
        let t = CPVoiceControlTemplate(voiceControlStates: [listening, working])
        voiceTemplate = t
        interface.presentTemplate(t, animated: true, completion: nil)
        t.activateVoiceControlState(withIdentifier: "listening")
        VoicePlanner.shared.micTapped()
        watchVoice()
    }

    private func watchVoice() {
        withObservationTracking { _ = VoicePlanner.shared.phase } onChange: { [weak self] in Task { @MainActor in self?.voiceChanged() } }
    }

    private func voiceChanged() {
        let planner = VoicePlanner.shared
        switch planner.phase {
        case .listening: voiceTemplate?.activateVoiceControlState(withIdentifier: "listening"); watchVoice()
        case .working: voiceTemplate?.activateVoiceControlState(withIdentifier: "working"); watchVoice()
        case .idle: voiceTemplate = nil
        case .card(let c):
            let text = c.readBack ?? "The trip is planned."
            var actions = [CPAlertAction(title: "Close", style: .cancel) { [weak self] _ in self?.interface?.dismissTemplate(animated: true, completion: nil); planner.dismiss() }]
            if c.plan.destination != nil, c.plan.route_request != nil {
                actions.insert(CPAlertAction(title: "Go", style: .default) { [weak self] _ in self?.interface?.dismissTemplate(animated: true, completion: nil); planner.go(c) }, at: 0)
            }
            actions.append(CPAlertAction(title: "Edit on iPhone", style: .default) { [weak self] _ in self?.interface?.dismissTemplate(animated: true, completion: nil); planner.edit(c) })
            present(alert: text, actions: actions)
        case .fallback(let f):
            present(alert: f.title + ". " + f.message, actions: [CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in self?.interface?.dismissTemplate(animated: true, completion: nil); planner.dismiss() }])
        }
    }

    private func present(alert text: String, actions: [CPAlertAction]) {
        guard let interface else { return }
        voiceTemplate = nil
        interface.dismissTemplate(animated: false) { _, _ in
            interface.presentTemplate(CPAlertTemplate(titleVariants: [text], actions: actions), animated: true, completion: nil)
        }
    }

    // MARK: CPMapTemplateDelegate

    /// Go on CarPlay and Start on the phone both start the phone's guidance; this mirrors it in the car.
    func mapTemplate(_ t: CPMapTemplate, startedTrip trip: CPTrip, using choice: CPRouteChoice) {
        model.startNavigation()
        syncGuidance()
    }

    private func syncGuidance() {
        if model.navigating, guidance == nil, let trip, let r = model.route {
            template.hideTripPreviews()
            let g = GuidanceAdapter(session: template.startNavigationSession(for: trip), steps: r.maneuvers.map(GuidanceAdapter.Step.init))
            (guidance, guidedRoute) = (g, model.routeID)
            template.updateEstimates(g.start(distance_m: r.distance_m, duration_s: r.duration_s), for: trip)
            template.leadingNavigationBarButtons = [CPBarButton(title: "End") { [weak self] _ in self?.model.stopNavigation() }]
            mapVC.follow()
        } else if !model.navigating, let g = guidance {
            g.session.cancelTrip()
            guidance = nil
            template.leadingNavigationBarButtons = []
            shownVersion = -1
            routeChanged()  // back to the preview of the same route
        }
    }

    /// One fix of live guidance: rebuild the maneuvers after a reroute, then update the session and the camera.
    private func guide(_ p: GuidanceProgress) {
        guard var g = guidance, let trip, let r = model.route else { return }
        if guidedRoute != model.routeID {
            g = GuidanceAdapter(session: g.session, steps: r.maneuvers.map(GuidanceAdapter.Step.init))
            (guidance, guidedRoute) = (g, model.routeID)
        }
        template.updateEstimates(g.update(step: p.step, toStep_m: p.toStep_m, toStep_s: p.toStep_s,
                                          remaining_m: p.remaining_m, remaining_s: p.remaining_s), for: trip)
        mapVC.track(p.shown, heading: p.shownBearing)
    }

    func mapTemplateShouldProvideNavigationMetadata(_ t: CPMapTemplate) -> Bool { true }
}

extension RouteModel {
    static let shared = RouteModel()
    private static var loading = false

    /// Shared by the phone screen and the CarPlay scene: the engine loads once, whichever connects first.
    func loadOnce() async {
        guard !Self.loading else { return }
        Self.loading = true
        await load()
    }
}
