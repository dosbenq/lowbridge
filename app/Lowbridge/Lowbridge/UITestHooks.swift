import Foundation
import LowbridgeEngine
import LowbridgeGuidance
import LowbridgePlaces
import SwiftUI

/// US-44: what the UI tests (`app/Lowbridge/UITests`) need from the app, all off unless the test passes the launch argument.
///
/// - `-uiFixture <dir>`: before anything reads the region folder, installs the files in `<dir>` (`*.graph`, `*.search.sqlite`)
///   as the region `uitest-durham` in Documents (replacing a previous copy) and clears the saved places. The test also passes
///   `-activeRegion uitest-durham` (a launch argument never reaches the stored settings).
/// - `-uiTest YES`: an invisible element (`uiStatus`) whose value is the route model's state, so a test waits for "engine ready",
///   "guidance on", "a new route since the start (a reroute)" and "arrived" instead of reading transient banners.
/// - `-uiAppearance dark|light`: the app in that appearance (the screenshot tests' night pictures).
/// - `-uiHideSimControls YES`: no simulated-drive badge and buttons over the map in a screenshot.
/// - `-uiSlowDown <camera m>,<police m>`: a speed camera and a police report that far along the route, so the
///   screenshot test has both cards (the fixture region has neither). Nothing is saved.
/// - `-uiWeather sample`: a made-up heavy rain forecast in place of the weather service (without it, UI tests have no weather or sun).
/// - `-uiSeedPlaces YES` (with `-uiFixture`): an invented Home, Work and three recent places, after the saved places are cleared.
/// - `-uiDrives YES`: two weeks of invented drives in place of the drive history. A UI test never reads or writes the real one.
enum UITestHooks {
    static let regionID = "uitest-durham"

    private static func argument(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
    static var enabled: Bool { argument("-uiTest") != nil }
    static var colorScheme: ColorScheme? { switch argument("-uiAppearance") { case "dark": .dark; case "light": .light; default: nil } }
    static var hidesSimControls: Bool { argument("-uiHideSimControls") != nil }
    static var sampleWeather: Bool { argument("-uiWeather") != nil }

    /// Where a UI test keeps its drives (emptied at every launch); nil outside UI tests.
    static var drivesFolder: URL? {
        guard enabled else { return nil }
        let dir = FileManager.default.temporaryDirectory.appending(path: "ui-drives", directoryHint: .isDirectory)
        let files = DriveFiles(folder: dir)
        files.deleteAll()
        if argument("-uiDrives") != nil { demoDrives().forEach { files.save($0) } }
        return dir
    }

    /// Commutes there and back on ten days of the last two weeks, and one work drive.
    private static func demoDrives() -> [DriveRecord] {
        let home = DriveEnd(lat: 36.0105, lon: -78.9210, name: "Home", saved: "home")
        let office = DriveEnd(lat: 35.9960, lon: -78.9030, name: "Work", saved: "work")
        let line = DriveLine.encode([DriveLine.Point(36.0105, -78.9210), DriveLine.Point(36.0046, -78.9195), DriveLine.Point(36.0000, -78.9100), DriveLine.Point(35.9960, -78.9030)])
        let today = Calendar.current.startOfDay(for: .now).timeIntervalSince1970
        func drive(_ day: Int, _ hour: Double, _ minutes: Double, _ from: DriveEnd, _ to: DriveEnd) -> DriveRecord {
            let start = today - Double(day) * 86_400 + hour * 3600
            var r = DriveRecord(id: "\(Int(start))", start: start, end: start + minutes * 60, from: from, to: to)
            r.distance_m = 9800; r.slow_s = minutes * 12; r.top_mps = 20.1; r.limitKnown_s = minutes * 45; r.over_s = 40; r.line = line
            r.guessPurpose()
            return r
        }
        let days: [Int] = [1, 2, 3, 4, 7, 8, 9, 10, 11, 14]
        var out: [DriveRecord] = days.flatMap { (d: Int) -> [DriveRecord] in
            [drive(d, 8, 21 + Double(d % 4) * 2, home, office), drive(d, 17.5, 27 + Double(d % 5) * 2, office, home)]
        }
        var visit = drive(2, 12, 18, office, DriveEnd(lat: 35.9917, lon: -78.9046, name: "Test client"))
        visit.purpose = .work; visit.purposeByDriver = true
        out.append(visit)
        return out
    }

    /// The weather service's three answers, in its shape, with heavy rain for two days from now.
    static let weatherAnswer: ForecastLoader.Fetch = { url in
        let time = { (s: Double) in ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: s)) }
        let s = url.absoluteString
        if s.contains("/points/") { return Data(#"{"properties":{"forecastHourly":"https://api.weather.gov/gridpoints/XXX/1,1/forecast/hourly"}}"#.utf8) }
        if s.contains("/alerts/") { return Data(#"{"features":[]}"#.utf8) }
        return Data(#"{"properties":{"periods":[{"startTime":"\#(time(-3600))","endTime":"\#(time(172_800))","shortForecast":"Heavy Rain","probabilityOfPrecipitation":{"value":90}}]}}"#.utf8)
    }

    static func demoWarnings(route r: Route, reports: inout [RoadReport]) -> [RoadWarning] {
        let m = (argument("-uiSlowDown") ?? "").split(separator: ",").compactMap { Double($0) }
        guard m.count == 2 else { return [] }
        let line = r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
        /// The point that far along the line, and nothing past its end.
        func point(_ x: Double) -> GeoPoint? {
            var d = 0.0
            for i in line.indices.dropFirst() {
                d += RouteTracker.meters(line[i - 1], line[i])
                if d >= x { return line[i] }
            }
            return nil
        }
        if let p = point(m[1]) {
            var report = RoadReport(id: "demo", kind: .police, at: p, course: nil, now: Date(timeIntervalSinceNow: -240))
            report.yes = 1
            reports.append(report)
        }
        guard let p = point(m[0]) else { return [] }
        var camera = RoadWarning(kind: .speedCamera, at_m: m[0], location: p)
        let posted = r.speed_limits?.first { m[0] >= $0.from_m && m[0] < $0.to_m }
        camera.limit = posted?.value; camera.limitUnit = posted?.unit
        return [camera]
    }

    @MainActor private static func seedPlaces() {
        let store = PlacesStore.shared
        store.setHome(Place(name: "Test home", lat: 36.0105, lon: -78.9210))
        store.setWork(Place(name: "Test office", lat: 35.9960, lon: -78.9030))
        for (name, lat, lon) in [("Test gym", 36.0070, -78.9260), ("Test library", 36.0030, -78.9300), ("Test bagel shop", 36.0010, -78.9145)] {
            store.addRecent(Place(name: name, lat: lat, lon: lon))  // the last added is shown first
        }
    }

    /// Called first in `didFinishLaunching`.
    static func install() {
        guard let dir = argument("-uiFixture") else { return }
        let fm = FileManager.default
        let region = URL.documentsDirectory.appending(path: "regions/\(regionID)", directoryHint: .isDirectory)
        try? fm.removeItem(at: region)
        try? fm.createDirectory(at: region, withIntermediateDirectories: true)
        var files: [[String: Any]] = []
        for (suffix, role) in [(".graph", "graph"), (".search.sqlite", "search")] {
            let name = "durham-ui" + suffix
            let src = URL(fileURLWithPath: dir).appending(path: name)
            guard fm.fileExists(atPath: src.path) else { NSLog("UITEST fixture file missing: %@", name); continue }
            try? fm.copyItem(at: src, to: region.appending(path: name))
            let size = (try? fm.attributesOfItem(atPath: src.path)[.size] as? Int) ?? 0
            files.append(["role": role, "name": name, "url": "", "size": size, "sha256": ""])
        }
        let entry: [String: Any] = ["id": regionID, "name": "Durham (UI tests)", "bbox": [-79.0, 35.94, -78.84, 36.06], "data_version": "local", "files": files]
        if let d = try? JSONSerialization.data(withJSONObject: entry) { try? d.write(to: region.appending(path: "installed.json")) }
        ParkedSpotStore.standard.clear()  // NAV-24
        MainActor.assumeIsolated {  // launch runs on the main thread
            PlacesStore.shared.clearAll()
            if argument("-uiSeedPlaces") != nil { seedPlaces() }
        }
    }
}

/// The test's window on the app's state. Nothing is drawn.
struct UITestStatus: View {
    @State private var model = RouteModel.shared
    @State private var sim = SimDrive.shared
    @State private var pick = PlacePick.shared  // NAV-21
    @State private var along = AlongSheetStatus.shared  // NAV-25
    @State private var walk = WalkSession.shared
    /// The route id when guidance began: a larger one later is a reroute.
    @State private var routeAtStart = -1

    var body: some View {
        if UITestHooks.enabled {
            Color.clear.frame(width: 4, height: 4)
                .accessibilityElement()
                .accessibilityIdentifier("uiStatus")
                .accessibilityValue(value)
                .onChange(of: model.navigating) { _, on in routeAtStart = on ? model.routeID : -1 }
        }
    }

    private var walkWord: String {
        switch walk.phase {
        case .idle: "idle"
        case .planning: "planning"
        case .preview: "preview"
        case .walking: "walking"
        case .arrived: "arrived"
        case .failed: "failed"
        }
    }

    /// The type of the maneuver ahead ("on_ramp", "off_ramp"), "none" without guidance.
    private var maneuverType: String {
        guard let p = model.progress, let ms = model.route?.maneuvers, ms.indices.contains(p.step) else { return "none" }
        return ms[p.step].type
    }

    private var value: String {
        var ready = false
        if case .ready = model.engineState { ready = true }
        let reroutes = model.navigating && routeAtStart >= 0 ? model.routeID - routeAtStart : 0
        return "engine=\(ready ? "ready" : "not-ready") route=\(model.route != nil ? 1 : 0) navigating=\(model.navigating ? 1 : 0) "
            + "reroutes=\(reroutes) arrived=\(model.progress?.arrived == true ? 1 : 0) sim=\(sim.active ? 1 : 0) voiceMuted=\(model.voice.muted ? 1 : 0) "
            + "card=\(pick.current?.kind.rawValue ?? "none") start=\(model.start != nil ? 1 : 0) dest=\(model.destination != nil ? 1 : 0) "
            + "routes=\(model.routes.count) selected=\(model.selected) preview=\(model.previewFits.map { $0 ? "fits" : "cut" } ?? "none") "
            + "arrivalSide=\(model.arrivalSession.side?.rawValue ?? "none") parking=\(model.arrivalSession.statusWord) parked=\(model.arrivalSession.parked != nil ? 1 : 0) "
            + "step=\(model.progress?.step ?? -1) toStep=\(model.progress.map { Int($0.toStep_m) } ?? -1) man=\(maneuverType) "
            + "crosswalk=\(model.crosswalkID == "\(model.routeID)-\(model.progress?.step ?? -1)" ? 1 : 0) crossq=\(TurnLaneLayers.lastCrossingQuery) turncam=\(TurnLaneDriver.lastView) lead=\(model.laneStageOverlay?.lead.count ?? 0) "
            + "busy=\(model.busy ? 1 : 0) walk=\(walkWord) walkEnd=\(walk.route?.coordinates.last.map { "\($0.lat),\($0.lon)" } ?? "none") along=\(along.text) car=\(CarSpot.shared.y) stops=\(model.stops.map(\.name).joined(separator: ";"))"
    }
}
