import AppIntents
import CoreLocation
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeTripPlanner

/// Siri and Shortcuts: "drive home with Lowbridge", "drive to <saved place> with Lowbridge", "stop navigation in Lowbridge".
/// App Intents and App Shortcuts need no entitlement and no setup by the driver, so they work with a free Apple ID (SiriKit would not).
/// The phrases take only saved places (Home, Work, favourites): iOS does not allow free text inside an App Shortcut phrase.

struct SavedPlaceEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Saved place"
    static var defaultQuery = SavedPlaceQuery()
    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ d: SavedDestination) { id = d.id; name = d.name }
}

struct SavedPlaceQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [SavedPlaceEntity] {
        identifiers.compactMap { PlacesStore.shared.places.savedDestination(id: $0) }.map(SavedPlaceEntity.init)
    }
    /// What the driver answered to "Which saved place?", compared as the voice planner compares names.
    @MainActor func entities(matching string: String) async throws -> [SavedPlaceEntity] {
        PlacesStore.shared.places.savedDestinations(matching: string) { PlaceResolver.similarity(query: $0, name: $1) }.map(SavedPlaceEntity.init)
    }
    @MainActor func suggestedEntities() async throws -> [SavedPlaceEntity] {
        PlacesStore.shared.places.savedDestinations.map(SavedPlaceEntity.init)
    }
}

struct DriveHomeIntent: AppIntent {
    static var title: LocalizedStringResource = "Drive home"
    static var description = IntentDescription("Starts guidance to your saved Home.")
    static var openAppWhenRun = true  // guidance needs the app in front: the map, the location and the screen kept on
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: SiriDrive.shared.drive(to: SavedDestination.homeID)))
    }
}

struct DriveToWorkIntent: AppIntent {
    static var title: LocalizedStringResource = "Drive to work"
    static var description = IntentDescription("Starts guidance to your saved Work.")
    static var openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: SiriDrive.shared.drive(to: SavedDestination.workID)))
    }
}

struct DriveToPlaceIntent: AppIntent {
    static var title: LocalizedStringResource = "Drive to a saved place"
    static var description = IntentDescription("Starts guidance to Home, Work or a favourite.")
    static var openAppWhenRun = true
    @Parameter(title: "Place", requestValueDialog: "Which saved place?") var place: SavedPlaceEntity
    static var parameterSummary: some ParameterSummary { Summary("Drive to \(\.$place)") }
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: SiriDrive.shared.drive(to: place.id)))
    }
}

struct StopNavigationIntent: AppIntent {
    static var title: LocalizedStringResource = "Stop navigation"
    static var description = IntentDescription("Ends the drive or walk that is being guided.")
    static var openAppWhenRun = false  // nothing to look at: the app keeps running behind whatever is on screen
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: IntentDialog(stringLiteral: SiriDrive.shared.stop()))
    }
}

/// "Report police in Lowbridge": the hands-free way to file a road report. It does not open the app or need a look.
enum ReportChoice: String, AppEnum {
    case police, crash, hazard, closed, construction
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Road report"
    static var caseDisplayRepresentations: [ReportChoice: DisplayRepresentation] = [
        .police: "police", .crash: "a crash", .hazard: "a hazard", .closed: "a closed road", .construction: "construction",
    ]
    var kind: ReportKind { ReportKind(rawValue: rawValue) ?? .hazard }
}

struct ReportIntent: AppIntent {
    static var title: LocalizedStringResource = "Report on the road"
    static var description = IntentDescription("Reports police, a crash, a hazard, a closed road or construction where you are.")
    static var openAppWhenRun = false
    @Parameter(title: "What", requestValueDialog: "What do you see?") var what: ReportChoice
    static var parameterSummary: some ParameterSummary { Summary("Report \(\.$what)") }
    /// Siri has been listening for a few seconds by the time this runs: the report goes where the car was before that.
    static let heard_s = 5.0
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = RouteModel.shared, kind = what.kind
        let said = !ReportStore.offered(kind, country: model.country) ? "That report isn't offered here."
            : model.report(kind, at: Date(timeIntervalSinceNow: -Self.heard_s)) != nil ? "\(kind.title) reported."
            : "Open Lowbridge and start a drive first. I don't have your position."
        return .result(dialog: IntentDialog(stringLiteral: said))
    }
}

/// The phrases Siri knows without any setup. Each has to name the app.
struct LowbridgeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: DriveHomeIntent(), phrases: [
            "Drive home with \(.applicationName)", "Drive home in \(.applicationName)", "Take me home with \(.applicationName)",
            "Navigate home with \(.applicationName)", "Start driving home with \(.applicationName)",
        ], shortTitle: "Drive home", systemImageName: "house.fill")
        AppShortcut(intent: DriveToWorkIntent(), phrases: [
            "Drive to work with \(.applicationName)", "Drive to work in \(.applicationName)", "Take me to work with \(.applicationName)",
            "Navigate to work with \(.applicationName)", "Start driving to work with \(.applicationName)",
        ], shortTitle: "Drive to work", systemImageName: "briefcase.fill")
        AppShortcut(intent: DriveToPlaceIntent(), phrases: [
            "Drive to \(\.$place) with \(.applicationName)", "Start driving to \(\.$place) with \(.applicationName)",
            "Take me to \(\.$place) with \(.applicationName)", "Navigate to \(\.$place) with \(.applicationName)",
            "Drive to a saved place with \(.applicationName)",
        ], shortTitle: "Drive to a saved place", systemImageName: "star.fill")
        AppShortcut(intent: StopNavigationIntent(), phrases: [
            "Stop navigation in \(.applicationName)", "Stop navigation with \(.applicationName)", "End navigation in \(.applicationName)",
            "Stop navigating with \(.applicationName)", "Stop \(.applicationName) navigation",
        ], shortTitle: "Stop navigation", systemImageName: "xmark.circle.fill")
        AppShortcut(intent: ReportIntent(), phrases: [
            "Report \(\.$what) in \(.applicationName)", "Report \(\.$what) with \(.applicationName)",
            "Report something in \(.applicationName)", "Report on the road with \(.applicationName)",
        ], shortTitle: "Report", systemImageName: "exclamationmark.bubble.fill")
    }
}

/// What the intents do. Each call answers Siri at once; planning the route can take longer than Siri waits, so it goes on in
/// the app, and anything that goes wrong after the answer is shown and spoken there.
@MainActor
final class SiriDrive {
    static let shared = SiriDrive()
    private var pending: Task<Void, Never>?

    /// Starts guidance to the saved place `id`; returns what Siri says.
    func drive(to id: String) -> String {
        if Onboarding.needed || Onboarding.helpNeeded { return "Open Lowbridge and finish the welcome screens first." }
        guard let d = PlacesStore.shared.places.savedDestination(id: id) else {
            switch id {
            case SavedDestination.homeID: return "You haven't saved Home yet. In Lowbridge, tap Set Home."
            case SavedDestination.workID: return "You haven't saved Work yet. In Lowbridge, tap Set Work."
            default: return "That place isn't saved any more."
            }
        }
        let location = CLLocationManager().authorizationStatus
        if location == .denied || location == .restricted { return "Lowbridge can't use your location. Allow it in Settings first." }
        pending?.cancel()
        pending = Task {
            await start(d)
            if !Task.isCancelled { pending = nil }
        }
        return "Getting the route \(Self.toward(d))."
    }

    /// Ends what is being guided, or the route still being planned; returns what Siri says.
    func stop() -> String {
        let planning = pending != nil
        pending?.cancel(); pending = nil
        let model = RouteModel.shared
        if WalkSession.shared.walking { WalkSession.shared.end(); return "Walking directions ended." }
        if model.navigating {
            let arrived = model.arrivalSession.latched
            model.stopNavigation()  // what the End button does: the route stays on the map
            if arrived || planning { model.reset() }
            return "Navigation stopped."
        }
        if planning { model.reset(); return "Okay, I won't start the route." }
        return "Lowbridge isn't navigating."
    }

    private static func toward(_ d: SavedDestination) -> String {
        switch d.id {
        case SavedDestination.homeID: "home"
        case SavedDestination.workID: "to work"
        default: "to \(d.name)"
        }
    }

    private func start(_ d: SavedDestination) async {
        let model = RouteModel.shared
        clearScreen()
        // A cold start: the map opens, the road data loads and the first fix arrives.
        guard await wait(seconds: 60, until: { !model.isPreparing && model.here != nil }) else {
            if !Task.isCancelled { fail(model.here == nil ? "I can't find your location yet, so I haven't started the route." : "The map isn't ready, so I haven't started the route.") }
            return
        }
        let c = d.place.coord
        func isSet() -> Bool { model.destination.map { $0.latitude == c.latitude && $0.longitude == c.longitude } ?? false }

        if model.navigating && !model.arrivalSession.latched {
            // Already driving somewhere: swap the destination under the guidance, so that a route that cannot be planned
            // (no signal) leaves the current one running.
            if isSet() && model.stops.isEmpty { model.voice.readBack("You're already on the way \(Self.toward(d))."); return }
            model.stops = []; model.destination = c; model.destinationName = d.place.name; model.overlayVersion += 1
            await model.compute()
            if Task.isCancelled { return }
            if isSet() && model.error == nil { model.stopsReached = 0 }
            else { model.voice.readBack("I couldn't plan a route \(Self.toward(d)). Carrying on as before.") }
            return
        }

        if model.navigating { model.stopNavigation() }  // arrived: that trip is over
        model.reset()
        model.tripTime = .now
        await model.setTrip(destination: c, name: d.place.name, stops: [], startNow: false)
        _ = await wait(seconds: 180, until: { !model.busy })  // a long trip reads its roads first
        guard !Task.isCancelled, isSet() else { return }  // stopped, or the driver chose somewhere else meanwhile
        guard model.route != nil, model.error == nil else { return fail(model.error ?? "I couldn't plan a route \(Self.toward(d)).") }
        if !model.navigating { model.startNavigation() }
    }

    /// Whatever else had the screen gives way to the drive.
    private func clearScreen() {
        WalkSession.shared.end()
        VoicePlanner.shared.dismiss()
        PlacePick.shared.clear()
        PlaceResults.shared.close()
        SketchPen.shared.active = false
        TripScreenState.shared.show = false
        if case .offered = TripResume.shared.state { TripResume.shared.dismiss() }  // the new drive replaces the interrupted one
    }

    private func wait(seconds: Double, until done: () -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 10) {
            if done() { return true }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return done()
    }

    /// The driver is not looking: say it, and leave it on screen.
    private func fail(_ why: String) {
        if !RouteModel.shared.navigating { RouteModel.shared.error = why }
        RouteModel.shared.voice.readBack(why)
    }

    /// Debug, for simulator checks (the simulator has no Siri): `-siri home`, `-siri work` or `-siri <saved place name>`,
    /// then `-siriStop <seconds>` to say "stop navigation" that long afterwards.
    func launchArguments() async {
        guard let said = UserDefaults.standard.string(forKey: "siri") else { return }
        let places = PlacesStore.shared.places
        let match = places.savedDestinations(matching: said) { PlaceResolver.similarity(query: $0, name: $1) }.first
        NSLog("SIRI %@ -> %@", said, drive(to: match?.id ?? said))
        let after = UserDefaults.standard.double(forKey: "siriStop")
        guard after > 0 else { return }
        try? await Task.sleep(for: .seconds(after))
        NSLog("SIRI stop -> %@", stop())
    }
}
