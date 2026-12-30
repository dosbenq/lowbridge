import CoreLocation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgeRegions
import LowbridgeSearch
import SwiftUI

/// Reconnects the region downloads' background URLSession and finishes what completed while the app was not running (#132).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UITestHooks.install()  // US-44: only with -uiFixture
        RegionManager.shared.reconnect()
        Task { @MainActor in Diagnostics.start() }  // US-43: MetricKit payloads and counters, on this device only
        StreamBench.setUp()  // WW-0: network meter when tiles stream or the bench runs
        LowbridgeShortcuts.updateAppShortcutParameters()  // Siri learns the saved places' names
        Task { @MainActor in  // saves that only look complete; after the first map and network state
            try? await Task.sleep(for: .seconds(5))
            await OfflineSaver.shared.repair()
        }
        OfflineBench.runIfRequested()  // NAV-5: only with -offlineBench save|check
        CellBench.runIfRequested()  // WW-7: only with -cellBench YES
        SearchBench.runIfRequested()  // only with -searchBench YES
        Task { @MainActor in SimDrive.shared.launch(); GPXDrive.shared.launch() }  // LB-092: only with -simDrive 1; NAV-17: only with -gpxDrive <file>
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        RegionManager.shared.handleBackgroundEvents(identifier, completionHandler)
    }
}

@main
struct LowbridgeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup { RootView().tint(Theme.go.color).preferredColorScheme(UITestHooks.colorScheme) }  // nil but in screenshot tests  // every screen follows the iPhone's Light/Dark appearance (LB-075)
            .onChange(of: phase) { _, p in
                if p == .active { DriveActivity.shared.appActive(RouteModel.shared) }
                if p == .background {
                    DrivingHistoryStore.shared.flush()  // LB-048
                    DriveLogStore.shared.checkpoint()   // drive history: the drive under way
                    MotionRecorder.shared.paused()      // LB-070: motion and GPS stop in the background
                    RouteModel.shared.laneMotion.stop() // LB-091: the next fix starts it again where it is wanted
                }
            }
    }
}

/// Full-screen offline map. The PMTiles file lives in Documents (see app/scripts/get_nc_tiles.sh).
struct MapScreen: View {
    @Environment(\.colorScheme) private var scheme
    @State private var showFPS = ProcessInfo.processInfo.arguments.contains("-fps")
    @State private var fps = FrameMeter.Reading()
    @State private var showAbout = false
    @State private var model = RouteModel.shared  // shared with the CarPlay scene
    @State private var voice = VoicePlanner.shared  // LB-065, shared with the CarPlay scene
    // `-style depth` at launch picks a look; otherwise the last one picked. (A launch argument shadows a stored
    // value of the same key, so the pick is saved under "look".)
    @State private var look = Look(rawValue: UserDefaults.standard.string(forKey: "style")
                                   ?? UserDefaults.standard.string(forKey: "look") ?? "") ?? .classic
    @State private var freeCamera = false  // LB-097: the driver moved the map; the Recenter button shows
    @State private var recenterTick = 0
    @State private var mapData = MapData.shared  // closed while a region is replaced or deleted (#133)
    @State private var pen = SketchPen.shared  // PL-1
    @State private var trip = TripScreenState.shared  // PL-8
    @State private var world = WorldCoverage.shared  // WW-19: is the map looking somewhere search and routing do not cover
    @State private var picker = PlacePick.shared  // NAV-21: the place card
    @State private var results = PlaceResults.shared  // pins on the map and the list under it
    @State private var walk = WalkSession.shared  // a walk being planned or walked
    @State private var parking = ParkingSession.shared  // where to leave the car near the destination
    @State private var homeTick = 0
    @State private var search: HomeSearch?  // the search opened from Home
    @State private var showHelp = false
    @State private var showDrives = false
    @State private var drivePreview = DrivePreview.shared  // one saved drive drawn on the map
    @State private var homeHeight: CGFloat = 0  // the map opens with your position above the sheet
    @State private var carFloor: CGFloat = 0  // driving: the bottom of the row over the drive bar, on the screen
    @State private var sheetDetent = MapScreen.restingDetent
    @State private var routeDetent = SheetDetent.mid
    @State private var beforePlace: (detent: SheetDetent, center: CLLocationCoordinate2D?, zoom: Double?)?  // what Back from a place returns to
    @State private var sheetRoom: CGFloat = 760  // from the bottom safe area to the top one; less while the keyboard is up
    private var tiles: URL { MapStyle.tilesURL }
    /// `-homeSheet small`: tests that tap the map start with the sheet low.
    private static var restingDetent: SheetDetent { UserDefaults.standard.string(forKey: "homeSheet") == "small" ? .low : .mid }

    var body: some View {
        Group { content }
            .overlay(alignment: .topLeading) { UITestStatus() }  // US-44: nothing unless -uiTest
            .sheet(isPresented: $showAbout, onDismiss: { TrafficMapDriver.shared.refreshAvailability() }) { SettingsView() }  // on the outside: the Regions screen stays up while the map is swapped
    }

    @ViewBuilder private var content: some View {
        if !mapData.open {
            ProgressView("Updating map data").controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if TileSource.enabled || TileStream.enabled || FileManager.default.fileExists(atPath: tiles.path) {  // WW-2: the map always opens (skeleton, cache, network)
            MapView(look: look, dark: scheme == .dark, onFrame: showFPS ? { r in fps = r; print("fps", r.text, model.laneStage.map { $0.showLanes ? "lanestage" : "lanestage-nolanes" } ?? "", String(format: "t=%.1f", CACurrentMediaTime())) } : nil, route: overlay,
                    landmarkStage: landmarkStage)
                .ignoresSafeArea()
                .overlay(alignment: .top) { if model.navigating && scheme != .dark { StatusScrim() } }  // map labels do not collide with the clock
                .overlay { if model.navigating { CoachGlow(player: model.voice.player) } }  // under the cards, over the map
                .overlay { sheetWatch }
                .overlay(alignment: .top) { topControls }
                .overlay(alignment: .bottom) { bottomControls }
                                .overlay(alignment: .trailing) { SimDriveOverlay() }  // LB-092
                .onChange(of: look) { UserDefaults.standard.set(look.rawValue, forKey: "look") }
                .onChange(of: model.route != nil) { _, has in if has { results.close() } else if !results.active && picker.current == nil { homeTick += 1 } }  // a route: the results are done
                .onChange(of: results.active) { _, on in if !on && model.route == nil { homeTick += 1 } }
                .onChange(of: model.navigating) { if model.navigating { pen.active = false; walk.end(); search = nil } }  // PL-1: the map is the driver's again (Siri can start a drive while a search is open)
                .onChange(of: model.destination != nil) { _, has in if has { walk.end(); sheetDetent = Self.restingDetent } }  // a drive was chosen instead of the walk
                .modifier(ParkingPresentation(model: model))  // where to leave the car
                .onChange(of: walk.active) { _, on in if !on && model.route == nil { homeTick += 1 } }
                .task { pen.launchDemo() }  // PL-1
                .task { if TripScreenState.launchOpen { trip.open() } }  // PL-8
                .fullScreenCover(isPresented: $trip.show, onDismiss: { if trip.typeAfterClose { trip.typeAfterClose = false; voice.enterManually() } }) {  // the sheet waits for the cover to go
                    TripScreenView(state: trip, speak: { voice.micTapped() }, draw: { pen.active = true })  // PL-8
                }
                .task { TripResume.shared.checkAtLaunch(model) }  // NAV-14: offer the trip a kill or crash interrupted
                .task { await model.loadOnce() }  // graph load and snap-index build run off the main thread
                .task { await voice.launchArguments() }  // LB-065: -voiceText / -voiceModelAnswer / -voiceRuns / -voiceDemo
                .task { await SiriDrive.shared.launchArguments() }  // -siri / -siriStop
                .sheet(isPresented: $voice.showManual) { ManualTripSheet(planner: voice) }
                .modifier(DrivesPresentation(model: model, showDrives: $showDrives, showAbout: $showAbout))
                .sheet(isPresented: $showHelp) { DrivingHelpChoice(button: "Done") { showHelp = false }.presentationDragIndicator(.visible) }
        } else {
            ContentUnavailableView {
                Label("No map file", systemImage: "map").onAppear { if LandmarkBench.requested { LandmarkBench.fail("no map file in Documents") } }
            } description: {
                Text("Download a region, or copy \(tiles.lastPathComponent) into the app's Documents folder.")
            } actions: {
                Button("Regions") { showAbout = true }.buttonStyle(.borderedProminent)
            }
        }
    }
}

extension MapScreen {
    /// Nothing is chosen yet and nothing else has the bottom of the screen: the Home sheet's time.
    private var homeIdle: Bool {
        if drivePreview.record != nil { return false }  // an old drive is on the map
        return !model.navigating && model.route == nil && model.destination == nil && !model.busy && model.error == nil
            && picker.current == nil && !pen.active && !voice.isActive && !model.addingStop && !results.active && !walk.active
    }

    /// The found places are what the bottom of the screen shows.
    private var listing: Bool {
        results.active && !model.navigating && model.route == nil && !model.busy && model.error == nil && !model.addingStop && picker.current == nil
    }

    /// Home, the search, the found places and a place are one sheet, which stays up from one to the next.
    private var browsing: Bool {
        if model.navigating || voice.isActive || pen.active { return false }
        return search != nil || picker.current != nil || listing || homeIdle  // not `model.searching`: it lags the sheet closing its own search by a frame
    }

    /// Nothing to see: it measures the room the sheet has and remembers what was there when a place opens. (A view of its
    /// own, so the map screen's long chain stays quick to type-check.)
    private var sheetWatch: some View {
        Color.clear
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sheetRoom = $0 }
            .onChange(of: picker.current != nil) { _, open in
                guard open else { return }
                beforePlace = (sheetDetent, world.mapCenter, world.mapZoom)
                sheetDetent = .mid
                search = nil
            }
            .onChange(of: model.destination?.latitude) { _, _ in routeDetent = .mid }  // a new route opens half way
            .allowsHitTesting(false)
    }

    /// Back from a place: the sheet and the map as they were when it opened.
    private func leavePlace() {
        picker.clear()
        guard let was = beforePlace else { return }
        beforePlace = nil
        sheetDetent = was.detent
        if let c = was.center, let z = was.zoom, model.route == nil, !model.freeDrive, !walk.walking {
            model.camera = CameraCommand(id: (model.camera?.id ?? 0) + 1, coords: [c], zoom: z)
        }
    }

    /// A route you have not set off on has the bottom of the screen (`RouteSheet`).
    private var routeShown: Bool { model.route != nil && !model.navigating && !browsing }

    /// Back from a route: the results and the place it was opened from.
    private func leaveRoute() {
        let place = RouteOrigin.shared.place, found = RouteOrigin.shared.results
        model.reset()
        if let found { results.restore(found) }
        if let place { picker.reopen(place) }
    }

    private var mapMenu: some View {
        MapMenuButton(look: $look, pen: pen, traffic: TrafficMapDriver.shared, model: model, about: { showAbout = true }, help: { showHelp = true }, trip: { trip.open() }, drives: { showDrives = true })
    }

    /// A route, the request for one and a walk each have their own way back: no search bar above them, except to add a stop.
    private var ownsScreen: Bool {
        (model.destination != nil || walk.active) && !model.addingStop && !voice.isActive && !pen.active
    }

    @ViewBuilder fileprivate var topControls: some View {
        if model.navigating {
            VStack(alignment: .leading, spacing: 8) {
                ManeuverCard(model: model)  // with the one thing under it: lane move, picture card, road warning (LB-041) or next light (LB-099)
                if showFPS { fpsButton.padding(.horizontal, 12) }
            }
        } else if walk.walking {
            WalkStepCard(walk: walk).padding(.horizontal, 12)
        } else if search == nil {  // the search is in the sheet, which has the screen
            VStack(alignment: .leading, spacing: 8) {
                if browsing && model.route == nil && model.destination == nil {
                    if sheetDetent != .full {  // behind a full sheet they peeked out at its corners
                        HStack(alignment: .top) {
                            BrandPill()
                            if showFPS { fpsButton }
                            Spacer(minLength: 8)
                            mapMenu
                        }
                    }
                } else if !(routeShown && routeDetent == .full) {
                    HStack(alignment: .top, spacing: 8) {
                        if showFPS { fpsButton }
                        if ownsScreen {
                            Spacer(minLength: 8)
                        } else {
                            SearchBar(model: model)
                            VoiceMicButton(planner: voice)  // LB-065
                        }
                        mapMenu
                    }
                }
                if !model.searching {  // LB-046: free drive's warning or curve; LB-099: next traffic light
                    FreeDriveChip(model: model); ApproxPositionChip(model: model); SignalAheadPill(model: model)
                }
                TrafficMapControls(driver: TrafficMapDriver.shared).frame(maxWidth: .infinity, alignment: .trailing)  // NAV-23: the legend
                    .padding(.top, homeIdle ? 40 : 0)
            }
            .padding(.horizontal, 12)
        }
    }

    fileprivate var bottomControls: some View {
        // With the sheet pulled all the way up there is no room for anything above it.
        let covered = (browsing && sheetDetent == .full) || (routeShown && routeDetent == .full)
        return VStack(alignment: .trailing, spacing: 6) {
            if !covered {
                OfflineBanner()  // NAV-5
                if world.viewOutside { OutsideCoverageBanner().frame(maxWidth: .infinity) }  // WW-19: view-only outside the coverage
                // NAV-14: Resume navigation after a kill. The offer shows on Home only, so it never covers a search, voice card or route.
                if !model.navigating && (!TripResume.shared.isOffering || (homeIdle && search == nil)) { ResumeOffer(state: TripResume.shared, model: model) }
                if !model.navigating { SketchPenPanel(pen: pen) }  // PL-1
                if voice.isActive && !model.navigating { VoicePlanCard(planner: voice).padding(.horizontal, 8) }  // LB-065
                if search == nil && !model.searching {
                    // While driving the credits go under the speed row: at a city turn the car is drawn low, where they stood.
                    if !model.navigating { Credits.link(terrain: look.usesTerrain) }
                    HStack(alignment: .bottom) {
                        if !(model.navigating && model.arrivalSession.latched) {  // LB-040: bottom-left, just above the ETA/End bar; gone once parked at the end
                            SpeedLimitBadge(badge: model.speedBadge).padding(.leading, 12)
                        }
                        Spacer(minLength: 8)
                        if model.navigating {  // the speaker, and LB-097's Recenter above it: bottom-right, clear of the card and the warning chip
                            VStack(alignment: .trailing, spacing: 8) {
                                if model.nearParkingEnd && !model.arrivalSession.latched && model.standingStill { ParkingButton(model: model) }
                                if freeCamera { RecenterButton { recenterTick += 1; freeCamera = false } }
                                if !model.arrivalSession.latched { ReportButton(model: model) }
                                GuidanceSoundButton(model: model)
                            }
                            .padding(.trailing, 12)
                        }
                        if model.freeDrive {
                            VStack(alignment: .trailing, spacing: 8) {
                                ReportButton(model: model)
                                FreeDriveButton(model: model)  // LB-046: while on, to end or mute it (it starts from the menu)
                            }
                            .padding(.trailing, 12)
                        }
                    }
                    .overlay(alignment: .bottom) { if let road = model.currentRoad { CurrentRoadPill(name: road) } }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { carFloor = $0 }  // the car stays above
                    if model.navigating { Credits.link(terrain: look.usesTerrain) }
                } else {
                    Credits.link(terrain: look.usesTerrain)  // the search at half height leaves the map on screen
                }
                if let n = picker.note { Text(n).font(Theme.Text.secondary).padding(8).background(.ultraThinMaterial, in: .capsule).padding(.horizontal, 8) }
                if homeIdle && search == nil && model.start != nil {  // "From here" with no destination yet: say so, and let it be undone
                    Button { model.start = nil; model.overlayVersion += 1 } label: {
                        Label("Start is a chosen point. Use my location", systemImage: "xmark.circle.fill").font(Theme.Text.tile)
                            .padding(.horizontal, 12).frame(minHeight: Theme.Size.minTap).background(Theme.panel.color, in: .capsule)
                    }
                    .buttonStyle(.plain).padding(.horizontal, 8).accessibilityIdentifier("start-reset")
                }
            }
            if browsing {
                BrowseSheet(model: model, voice: voice, results: results, pick: picker, search: $search, detent: $sheetDetent, room: sheetRoom, listing: listing,
                            details: { picker.show(hit: $0) },
                            browse: { c in results.start(.init(title: c.title, symbol: c.symbol, tint: c.tint, queries: c.queries)) },
                            walk: { results.start(.init(title: "Walk to", symbol: "figure.walk", tint: Theme.catWalk, queries: [], walk: true)) },
                            planTrip: { trip.open() }, help: { showHelp = true },
                            onRest: { homeHeight = $0; results.sheetHeight = $0 }, leavePlace: leavePlace)
            } else if !model.navigating && (model.searching || voice.isActive || pen.active) {
                EmptyView()  // searching, speaking or drawing has the screen; nothing under it but the map
            } else if walk.active && !model.navigating && picker.current == nil && !results.active && model.destination == nil {
                WalkPanel(walk: walk)
            } else if let old = drivePreview.record, !model.navigating {
                DrivePreviewCard(record: old)
            } else if let r = model.route, !model.navigating {
                RouteSheet(model: model, route: r, detent: $routeDetent, room: sheetRoom, back: RouteOrigin.shared.exists ? leaveRoute : nil)
            } else if model.navigating || model.destination != nil || model.busy || model.error != nil || model.addingStop || model.isPreparing {
                RoutePanel(model: model).padding(.horizontal, model.navigating ? 0 : 8)
            }
        }
    }

    private var fpsButton: some View {
        Button(showFPS ? fps.text : "fps") { showFPS.toggle() }
            .font(.caption.monospacedDigit())
            .frame(maxWidth: showFPS ? 70 : nil)
            .padding(6)
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 6))
    }

    /// LB-074: landmarks hide in the lane stage: while LB-068 draws the lanes, and in the whole stage window of the app's shared
    /// rule (LB-067 lane moments, within 0.5 mi), which also covers a stage with the lane estimate under 80% (no lanes drawn).
    private var landmarkStage: Landmarks.Stage {
        guard model.navigating, let r = model.route, let p = model.progress, !r.maneuvers.isEmpty else { return .overview }
        if model.laneStage?.showLanes == true { return .lane }
        return RoadWarnings.inLaneStage(route: r, step: min(p.step, r.maneuvers.count - 1), toStep_m: p.toStep_m) ? .lane : .cruise
    }

    /// The streets and lots are on the map while the list is open and at the end of a drive.
    private var parkingOverlay: ParkingOverlay {
        var o = parking.overlay(shown: !walk.active && (parking.showing || model.nearParkingEnd))
        // the saved car stands on the map, except while driving away from it
        if let p = model.arrivalSession.parked, !model.navigating || model.arrivalSession.latched {
            o.car = .init(latitude: p.latitude, longitude: p.longitude)
            o.version = (o.version &* 1_000_003 &+ Int(p.latitude * 1e5) &* 31 &+ Int(p.longitude * 1e5)) | 1
        }
        return o
    }

    private var overlay: MapView.RouteOverlay {
        // A start dot only where there is something to start from: with nothing chosen it would ring the location dot.
        let from = model.navigating || walk.walking || (model.start == nil && model.destination == nil && walk.destination == nil) ? nil : model.origin
        // An old drive is drawn only when the map has nothing of its own to show.
        let showOld = !walk.active && !model.navigating && model.route == nil && model.destination == nil && drivePreview.record != nil
        let old: [CLLocationCoordinate2D]? = showOld ? drivePreview.line : nil
        let shownLine: [CLLocationCoordinate2D] = old ?? (walk.active ? walk.line : model.line)
        let startDot: CLLocationCoordinate2D? = old?.first ?? from
        let endPin: CLLocationCoordinate2D? = old?.last ?? walk.destination ?? model.destination
        let driven_m: Double = walk.active ? 0 : model.drivenDrawn_m
        return .init(line: shownLine, start: startDot, end: endPin, stops: model.stops.map(\.coord), alts: model.altLines, times: walk.active ? [] : model.timeLabels,
              signs: model.mapSigns, country: model.country, lightFix: walk.walking ? nil : model.lightFix, next: model.nextManeuverIndex, moments: model.momentPins, version: (model.overlayVersion &* 31 &+ picker.version) &* 31 &+ walk.version, camera: model.camera, follow: model.arrivalSession.latched ? nil : model.progress,  // NAV-24: at the arrival the camera frames the car and the pin
              facingUnknown: model.facingUnknown,
              followUser: (walk.walking || model.freeDrive) && !model.navigating && !GPXDrive.shared.active && old == nil, onFoot: walk.walking,
              idle: !model.navigating && !model.freeDrive && !walk.walking,
              lanes: model.laneStageOverlay, turnLanes: model.turnLaneOverlay, crossing: model.crossingCheck,
              onCrossing: { model.crosswalkID = $0 }, recenterTick: recenterTick, onFreeMode: { freeCamera = $0 },
              onLongPress: { model.longPress($0) }, onTap: { picker.tap($0) }, pin: picker.current.map(\.coord), slow: model.slowShare, onChoose: { model.choose($0) },
              onLocation: { NavBackground.shared.deliver($0, into: model) },  // LB-092: dropped while a simulated drive runs
              marker: model.positionMarker,
              driven_m: driven_m,
              trail: walk.active || !model.navigating ? [] : model.drivenTrail,
              pen: pen.overlay, bottomCover: homeHeight,
              results: .init(coords: results.hits.map(\.coord), selected: results.selected, tint: results.kind?.tint ?? Theme.catTrip, version: results.version),
              onResult: { picker.clear(); results.select($0) },
              parking: parkingOverlay, homeTick: homeTick, carFloor: model.navigating ? carFloor : 0)
    }
}

/// The road being driven, under the car.
private struct CurrentRoadPill: View {
    var name: String
    var body: some View {
        Text(name).font(Theme.Text.tile).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(Theme.panel.color, in: .rect(cornerRadius: 12))
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
            .frame(maxWidth: 130)  // between the speed sign and the speaker
            .accessibilityLabel("On \(name)")
            .accessibilityIdentifier("current-road")
    }
}

extension RouteModel {
    /// The road the car is on: the one the last maneuver led onto. nil when unnamed, off the route or arrived.
    var currentRoad: String? {
        guard navigating, !rerouting, !arrivalSession.latched, let p = progress, !p.arrived, p.offset_m < 30,
              let ms = route?.maneuvers, p.step > 0, p.step <= ms.count else { return nil }
        let road = ms[p.step - 1].road
        return road.isEmpty ? nil : road
    }
}

/// A soft band under the status bar while navigating in the light appearance, fading into the map.
private struct StatusScrim: View {
    var body: some View {
        LinearGradient(stops: [.init(color: Theme.panel.color.opacity(0.92), location: 0), .init(color: Theme.panel.color.opacity(0.8), location: 0.6), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 72)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Map credits, required by ODbL (OpenStreetMap) and the Protomaps basemap license. Shown on the map and in About.
enum Credits {
    static let osm = URL(string: "https://www.openstreetmap.org/copyright")!
    static let overture = URL(string: "https://docs.overturemaps.org/attribution/")!
    static let html = "<a href=\"https://www.openstreetmap.org/copyright\">© OpenStreetMap contributors</a>, <a href=\"https://protomaps.com\">Protomaps</a>"

    static func link(terrain: Bool) -> some View {
        Link(destination: osm) {
            Text("© OpenStreetMap contributors · Protomaps" + (terrain ? " · Terrain: USGS, NOAA" : ""))
        }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 4))
            .padding(.trailing, 12)
            .dynamicTypeSize(...DynamicTypeSize.large)  // a credit, not something to read on the road: it does not grow with the text
            .accessibilityIdentifier("map-credit")
    }
}

/// LB-084: the licence texts the Overture Maps Places data in search requires (CDLA-Permissive-2.0, Foursquare NOTICE, Apache-2.0).
struct DataLicensesView: View {
    var body: some View {
        List {
            Section {
                ForEach(DataLicenses.texts, id: \.title) { t in
                    NavigationLink(t.title) {
                        ScrollView { Text(t.text).font(.footnote.monospaced()).textSelection(.enabled).padding() }
                            .navigationTitle(t.title).navigationBarTitleDisplayMode(.inline)
                    }
                }
            }
            Section {  // NAV-4: one line for each source of the address layers
                ForEach(AddressSource.all) { s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.credit)
                        Text(s.licence).font(.caption).foregroundStyle(.secondary)
                        if !s.notice.isEmpty { Text(s.notice).font(.caption).foregroundStyle(.secondary) }
                        if let u = URL(string: s.link) { Link("Terms", destination: u).font(.caption) }
                    }
                }
            } header: { Text("Address sources") } footer: { Text("Street names were capitalised and house numbers packed by street. Positions are the publishers'.") }
        }
        .navigationTitle("Place data licences")
    }
}

/// NAV-8: the data set the app is using, from the last manifest it fetched (or the built-in default).
enum DataVersion {
    static var line: String {
        let m = (try? Data(contentsOf: TileSource.manifestURL)).flatMap { try? WorldManifest.decode($0) }
        let cells = m?.cells?.version ?? CellSource.defaultVersion
        return "\(m?.dataVersion ?? cells) · map \(m?.version ?? "not fetched yet")"
    }
}

/// Settings, in the order a driver looks for things: the help and the voice, warnings, maps, what is kept. Credits are
/// behind "About Lowbridge", and what is only there for testing behind "Advanced".
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    @AppStorage(SpeedBadge.marginKey) private var speedMargin = 5  // LB-040

    var body: some View {
        NavigationStack {
            List {
                DriverLevelSection()  // ND-1: Proficient / New to US driving / Beginner
                VoiceSettingsSection()  // NAV-14: voice, volume, alerts only, units, calls
                Section("Speed limit") {
                    Stepper("Turn red when over by \(speedMargin)", value: $speedMargin, in: 0...15)
                    Text("Your speed shows on the map while you drive. It turns red once you are this far over the posted limit (mph or km/h, as posted).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                RoadWarningSettingsSection(country: RouteModel.shared.country)  // LB-041
                FreeDriveSettingsSection()  // LB-046
                Section("Maps") {
                    NavigationLink("Offline maps") { OfflineMapsView() }  // NAV-5
                    NavigationLink("Regions") { RegionsView() }
                    LabeledContent("Data version", value: DataVersion.line)  // NAV-8: what a tester has
                }
                LiveTrafficSection()  // LB-199: TomTom key (Keychain) and the live traffic toggle
                WeatherAheadSection()
                Section {
                    NavigationLink("Your drives") { DriveHistoryView() }
                }
                Section("Privacy and history") {
                    NavigationLink("What is stored and sent") { PrivacyView() }
                    Text("Recent, home, work and favourite destinations, where you parked, and the turns you take (to prefer your usual roads and say less where you know them) are kept only on this device.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Clear saved places", role: .destructive) { confirmClear = true }
                        .confirmationDialog("Clear recents, home, work, favourites and the saved parking spot?", isPresented: $confirmClear, titleVisibility: .visible) {
                            Button("Clear", role: .destructive) { PlacesStore.shared.clearAll(); RouteModel.shared.arrivalSession.forgetParked() }
                        }
                    UsualRoadsToggle()
                    ClearDrivingHistoryButton()
                }
                Section {
                    NavigationLink("About Lowbridge") { AboutView() }.accessibilityIdentifier("settings-about")
                    NavigationLink("Advanced") { AdvancedSettingsView(close: { dismiss() }) }.accessibilityIdentifier("settings-advanced")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Settings > About Lowbridge: what the app is, its version, and the credits and licences the map and place data require.
struct AboutView: View {
    var body: some View {
        List {
            Section {
                Text("Lowbridge is a map of the United States that keeps working without a connection: save an area or a trip and it draws, searches and routes offline. Routes can take your vehicle\u{2019}s height and weight into account. Map data can be wrong, so always obey road signs.")
                LabeledContent("Version", value: AppInfo.version)
                Button("Show the welcome screens again") { Onboarding.reset() }  // NAV-10: shown on the next launch
            }
            Section("Map credits") {
                Link("© OpenStreetMap contributors", destination: Credits.osm)
                Text("Map data is available under the Open Database License (ODbL).")
                    .font(.footnote).foregroundStyle(.secondary)
                Link("Places: Overture Maps Foundation", destination: Credits.overture)  // LB-084: search places not in OSM
                Text(DataLicenses.overtureCredit + ". Places from OpenStreetMap are used where both have one.")
                    .font(.footnote).foregroundStyle(.secondary)
                NavigationLink("Place data licences") { DataLicensesView() }
                Link("Protomaps basemap", destination: URL(string: "https://protomaps.com")!)
                Text(Look.terrainCredit + " (AWS Terrain Tiles, Terrain look only).")
                    .font(.footnote).foregroundStyle(.secondary)
                NavigationLink("Licences and credits") { LegalView() }  // NAV-10
            }
        }
        .navigationTitle("About Lowbridge")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings > Advanced: the cache, diagnostics and the test tools.
struct AdvancedSettingsView: View {
    var close: () -> Void
    @AppStorage("streamtiles") private var streamTiles = false  // WW-0 debug setting, off by default

    var body: some View {
        List {
            TileCacheSection()  // WW-2
            DiagnosticsSection()  // US-43
            SimDriveSection(close: close)  // LB-092
            Section("Lane testing") {
                NavigationLink("Motion recording") { MotionRecordingView() }  // LB-070
            }
            Section {
                Toggle("Stream map tiles from URL", isOn: $streamTiles)
            } header: { Text("Debug") } footer: {
                Text("Reads the map from a test copy on the internet instead of this iPhone. Applies the next time the app starts.")
            }
        }
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }
}
