import AVFoundation
import CoreLocation
import LowbridgeEngine
import LowbridgeGuidance
import Speech
import SwiftUI

// Upcoming road warnings (LB-041). What to show and say comes from `RoadWarnings` and `RoadWarningAnnouncer` in
// app/Guidance (tested there); this file draws the chip under the maneuver card, the route sheet's summary and the
// settings, and asks the voice for spoken alerts. Placement follows the lane-level concept doc: in Cruise the chip uses
// the slot under the maneuver card; in the lane stage that slot belongs to the lane cue, so the chip steps aside.

/// Settings keys and the region's rules.
enum RoadWarningSettings {
    static let spokenKey = "roadWarningsSpoken"     // Bool, default on
    static let camerasKey = "speedCameraAlerts"     // "on", "off", or unset (the country's default)
    static var spoken: Bool { UserDefaults.standard.object(forKey: spokenKey) as? Bool ?? true }
    static var cameraSetting: Bool? {
        switch UserDefaults.standard.string(forKey: camerasKey) { case "on": true; case "off": false; default: nil }
    }
    /// Countries that post limits and distances in feet and miles (and short tons).
    static func imperial(_ country: String) -> Bool { ["US", "GB", "LR", "MM"].contains(country.uppercased()) }
    /// US and Canada draw yellow diamonds; elsewhere the red-bordered triangles and circles of the Vienna Convention.
    static func usStyle(_ country: String) -> Bool { ["US", "CA"].contains(country.uppercased()) }
}

/// Where reports are shared (server/reports). The address is not in the repository (it names the owner's account): the build
/// reads it from `MapAssets/report-server.txt`, a file git ignores. Without one, reports stay on this phone. `reportServer` in
/// UserDefaults overrides it.
enum ReportServer {
    static let url: URL? = {
        let built = Bundle.main.url(forResource: "report-server", withExtension: "txt", subdirectory: "MapAssets")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let s = (UserDefaults.standard.string(forKey: "reportServer") ?? built ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return s.hasPrefix("https://") ? URL(string: s) : nil
    }()
}

/// Drivers' road reports (RoadReports.swift): this phone's own, kept in Application Support and left out of backups, and with a
/// report server everyone's. A request carries a report's kind, place and heading, or the map squares around the car and the
/// route ahead: no account and no identifier.
@MainActor @Observable final class ReportStore {
    static let shared = ReportStore()
    nonisolated static let askKey = "roadReportsAsk"  // Bool, default on
    private(set) var version = 0
    /// Own reports not on the server: all of them without one.
    private(set) var own: [RoadReport]
    private var server: [RoadReport] = []
    @ObservationIgnored private var mine = Set(UserDefaults.standard.stringArray(forKey: "roadReportsMine") ?? [])
    @ObservationIgnored private var undoTokens: [String: String] = [:]
    /// The last minute of positions: a report is placed where the car was when the driver began it.
    @ObservationIgnored private var fixes: [(location: CLLocation, at: Date)] = []
    @ObservationIgnored private var fetched = Date.distantPast
    @ObservationIgnored private var cached: (version: Int, minute: Int, reports: [RoadReport])?
    @ObservationIgnored private var still = StillThere()
    private let file = URL.applicationSupportDirectory.appending(path: "road-reports.json")
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral  // no cookies, nothing cached
        c.timeoutIntervalForRequest = 10
        return URLSession(configuration: c)
    }()

    private init() {
        own = (try? JSONDecoder().decode([RoadReport].self, from: Data(contentsOf: file))) ?? []
        try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: "police-reports.json"))  // the old saved spots
    }

    /// Police are not reported where camera warnings are not allowed.
    static func offered(_ kind: ReportKind, country: String) -> Bool {
        kind != .police || ![.banned, .dangerZonesOnly].contains(SpeedCameraAlerts.legality(country))
    }

    func note(_ loc: CLLocation) {
        let now = Date()
        fixes.removeAll { now.timeIntervalSince($0.at) > 60 }
        fixes.append((loc, now))
    }
    var lastFix: CLLocation? { fixes.last.flatMap { Date().timeIntervalSince($0.at) < 15 ? $0.location : nil } }
    /// Where the car was at `date`; nil when there was no position within 15 s of it.
    func fix(at date: Date) -> CLLocation? {
        fixes.min { abs($0.at.timeIntervalSince(date)) < abs($1.at.timeIntervalSince(date)) }
            .flatMap { abs($0.at.timeIntervalSince(date)) < 15 ? $0.location : nil }
    }

    func reports(country: String) -> [RoadReport] {
        let now = Date(), minute = Int(now.timeIntervalSinceReferenceDate / 60)
        if let c = cached, c.version == version, c.minute == minute { return c.reports }
        let r = ReportRules.merged(server: server, phone: own, mine: mine, now: now).filter { Self.offered($0.kind, country: country) }
        cached = (version, minute, r)
        return r
    }

    /// A report of `kind` where the car was at `date`. nil when there is no position. `otherSide`: heading the other way.
    func add(_ kind: ReportKind, otherSide: Bool = false, at date: Date = .now, snapped: GeoPoint? = nil) -> String? {
        guard let loc = fix(at: date) else { return nil }
        let course = loc.course >= 0 && loc.speed > 2 ? (loc.course + (otherSide ? 180 : 0)).truncatingRemainder(dividingBy: 360) : nil
        let r = RoadReport(kind: kind, at: snapped ?? GeoPoint(loc.coordinate), course: course, now: .now, mine: true)
        own.append(r)
        changed()
        Task { await send(r.id) }
        return r.id
    }

    func undo(_ id: String) {
        // The id the phone gave it may since have become the server's.
        let id = renamed[id] ?? id
        own.removeAll { $0.id == id }
        server.removeAll { $0.id == id }
        changed()
        guard let base = ReportServer.url, let token = undoTokens[id] else { return }
        var url = URLComponents(url: base.appending(path: "v1/reports/\(id)"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "undo", value: token)]
        var req = URLRequest(url: url.url!); req.httpMethod = "DELETE"
        Task { _ = try? await session.data(for: req) }
    }

    func vote(_ id: String, there: Bool) {
        if let i = server.firstIndex(where: { $0.id == id }) { server[i].answer(there, now: .now) }
        if let i = own.firstIndex(where: { $0.id == id }) { own[i].answer(there, now: .now) }
        changed()
        guard let base = ReportServer.url else { return }
        Task { _ = await post(base.appending(path: "v1/reports/\(id)/votes"), ["vote": there ? "yes" : "no"]) }
    }

    func clear() { own = []; server = []; changed() }

    /// The report to ask "still there?" about on this fix, if any.
    func due(here: GeoPoint, course: Double?, quiet: Bool, country: String) -> RoadReport? {
        still.due(reports(country: country), here: here, course: course, quiet: quiet, now: .now)
    }

    /// The reports around the car and along the route ahead, at most every 90 seconds.
    func refresh(here: GeoPoint, ahead: () -> [GeoPoint]) {
        guard let base = ReportServer.url, Date().timeIntervalSince(fetched) >= 90 else { return }
        fetched = Date()
        var url = URLComponents(url: base.appending(path: "v1/reports"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "tiles", value: ReportTiles.wanted(here: here, ahead: ahead()).joined(separator: ","))]
        Task {
            for r in own { await send(r.id) }  // any that found no connection
            guard let (data, resp) = try? await session.data(from: url.url!), (resp as? HTTPURLResponse)?.statusCode == 200,
                  let wire = try? JSONDecoder().decode(ReportWire.self, from: data) else { return }
            server = (wire.reports ?? []).compactMap { $0.report(now: .now) }
            changed()
        }
    }

    @ObservationIgnored private var renamed: [String: String] = [:]
    @ObservationIgnored private var sending: Set<String> = []

    private func send(_ id: String) async {
        guard let base = ReportServer.url, !sending.contains(id), let r = own.first(where: { $0.id == id }),
              Date().timeIntervalSince(r.created) < 600 else { return }
        sending.insert(id); defer { sending.remove(id) }
        var body: [String: Any] = ["kind": r.kind.rawValue, "lat": r.lat, "lon": r.lon, "age_s": Int(Date().timeIntervalSince(r.created))]
        if let c = r.course { body["course"] = c }
        guard let wire = await post(base.appending(path: "v1/reports"), body), var sent = wire.report?.report(now: .now),
              own.contains(where: { $0.id == id }) else { return }  // undone while it was on its way
        sent.mine = true
        mine.insert(sent.id)
        UserDefaults.standard.set(Array(mine.suffix(200)), forKey: "roadReportsMine")
        undoTokens[sent.id] = wire.undo
        renamed[id] = sent.id
        own.removeAll { $0.id == id }
        server.removeAll { $0.id == sent.id }
        server.append(sent)
        changed()
    }

    private func post(_ url: URL, _ body: [String: Any]) async -> ReportWire? {
        var req = URLRequest(url: url); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await session.data(for: req), let code = (resp as? HTTPURLResponse)?.statusCode, code < 300 else { return nil }
        return try? JSONDecoder().decode(ReportWire.self, from: data)
    }

    private func changed() {
        version += 1
        own.removeAll { !$0.live(.now) }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(own).write(to: file, options: .atomic)
            var f = file, rv = URLResourceValues(); rv.isExcludedFromBackup = true
            try f.setResourceValues(rv)
        } catch { NSLog("ROAD_REPORTS not saved: %@", "\(error)") }
    }
}

/// Reporting by voice, and "still there?": one short on-device listen, never while anything else is being said.
@MainActor @Observable final class ReportVoice {
    static let shared = ReportVoice()
    enum State: Equatable { case idle, listening(String), said(String, id: String?) }
    private(set) var state = State.idle
    @ObservationIgnored private let listener = SpeechListener()
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Already allowed: nothing here ever puts a permission prompt in front of a moving driver.
    static var allowed: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVAudioApplication.shared.recordPermission == .granted
    }
    var busy: Bool { if case .listening = state { true } else { false } }

    /// "What do you see?", then the kind. The report is placed where the car was at the tap.
    func report(_ model: RouteModel) {
        guard !busy else { return }
        guard Self.allowed else {
            let how = "To report while driving, say: Siri, report police in Lowbridge."
            model.voice.readBack(how)
            state = .said(how, id: nil)
            return
        }
        let began = Date()
        state = .listening("Say police, crash, hazard, closed or construction")
        task = Task {
            model.voice.readBack("What do you see?")
            let heard = await hear(model, seconds: 5)
            guard !Task.isCancelled else { return }
            guard let k = ReportKind.heard(heard), ReportStore.offered(k.kind, country: model.country) else {
                model.voice.readBack("I didn't catch that. Nothing reported.")
                state = .said("Didn't catch that", id: nil)
                return
            }
            file(model, k.kind, otherSide: k.otherSide, at: began, aloud: true)
        }
    }

    func file(_ model: RouteModel, _ kind: ReportKind, otherSide: Bool = false, at date: Date = .now, aloud: Bool) {
        guard let id = model.report(kind, otherSide: otherSide, at: date) else {
            if aloud { model.voice.readBack("I don't have your position yet.") }
            state = .said("No position yet", id: nil)
            return
        }
        if aloud { model.voice.readBack("\(kind.title) reported.") }
        state = .said("\(kind.title) reported", id: id)
    }

    /// Asks about a report just passed. Silence, or anything but yes or no, changes nothing.
    func ask(_ report: RoadReport, model: RouteModel) {
        guard !busy, Self.allowed, UserDefaults.standard.object(forKey: ReportStore.askKey) as? Bool ?? true, !model.voice.muted,
              model.voice.ask(ReportText.question(report.kind), room_s: StillThere.quietBeforeTurn_s) else { return }
        state = .listening("Still there? Say yes or no")
        task = Task {
            let heard = await hear(model, seconds: 4)
            guard !Task.isCancelled else { return }
            if let there = ReportText.answer(heard) {
                ReportStore.shared.vote(report.id, there: there)
                model.voice.readBack("Thanks.")
                state = .said(there ? "Marked still there" : "Marked gone", id: nil)
            } else {
                state = .idle
            }
        }
    }

    func dismiss() { task?.cancel(); listener.stop(); state = .idle }  // `stop` ends the listen, so `hear` returns

    /// Waits for the voice to finish, then listens for at most `seconds`.
    private func hear(_ model: RouteModel, seconds: Double) async -> String {
        for _ in 0..<80 where model.voice.speaking { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled, !model.voice.speaking else { return "" }
        var limit: Task<Void, Never>?
        let text: String = await withCheckedContinuation { done in
            do {
                try listener.start(partial: { _ in }, end: { done.resume(returning: $0) })
                limit = Task { try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { listener.stop() } }
            } catch {
                done.resume(returning: "")
            }
        }
        limit?.cancel()  // or it would cut a later listen short
        return text
    }
}

@MainActor private enum RoadWarningCache {
    static var key: (route: Int, vehicle: VehicleProfile, cameras: Bool, reports: Int, minute: Int)?
    static var warnings: [RoadWarning] = []
}

extension RouteModel {
    /// The speed of the newest fix, m/s; nil when it says none. Read with `here`, which moves with every fix, so a view follows it.
    private var fixSpeed: Double? {
        _ = here
        return ReportStore.shared.lastFix.flatMap { $0.speed >= 0 ? $0.speed : nil }
    }
    /// Standing: what takes reading or a second tap may be offered.
    var standingStill: Bool { fixSpeed.map { $0 < 1 } ?? false }
    /// Under way again: what was opened while standing closes.
    var underWay: Bool { fixSpeed.map { $0 > 3 } ?? false }

    /// The graph's country (graph.md `METADATA.country`), "US" until the engine is loaded.
    var country: String { engine?.graph.metadata["country"] as? String ?? "US" }

    /// Every warning on the current route, worked out once per route, vehicle and camera setting.
    var roadWarningList: [RoadWarning] {
        guard let r = route else { return [] }
        let cams = SpeedCameraAlerts.enabled(country: country, setting: RoadWarningSettings.cameraSetting)
        let store = ReportStore.shared, minute = Int(Date().timeIntervalSinceReferenceDate / 60)  // reports expire by the clock
        if let k = RoadWarningCache.key, k.route == routeID, k.vehicle == vehicle, k.cameras == cams, k.reports == store.version, k.minute == minute { return RoadWarningCache.warnings }
        var reports = store.reports(country: country)
        var all = UITestHooks.demoWarnings(route: r, reports: &reports)
        all += RoadWarnings.all(route: r, vehicle: vehicle.request, cameras: cams, reports: reports, listed: CameraList.bundled)
        RoadWarningCache.warnings = all.sorted { $0.at_m < $1.at_m }
        RoadWarningCache.key = (routeID, vehicle, cams, store.version, minute)
        return RoadWarningCache.warnings
    }

    /// The leg's route speed: the road's speed class, for the look-ahead (shorter in town, longer on highways) and the voice.
    var legSpeed: Double {
        guard let ms = route?.maneuvers, let p = progress, p.step > 0, p.step < ms.count else { return 0 }
        let prev = ms[p.step - 1]
        return prev.duration_s > 0 ? prev.distance_m / prev.duration_s : 0
    }

    /// Route distance already driven; 0 when not navigating.
    var traveled_m: Double {
        guard let r = route, let p = progress else { return 0 }
        return max(r.distance_m - p.remaining_m, 0)
    }

    /// What the slot under the maneuver card shows on this fix; nil when not navigating.
    var roadWarnings: RoadWarnings.Selection? {
        guard navigating, let r = route, let p = progress, !p.arrived else { return nil }
        let lane = RoadWarnings.inLaneStage(route: r, step: min(p.step, r.maneuvers.count - 1), toStep_m: p.toStep_m)  // LB-067 lane moments
        return RoadWarnings.select(roadWarningList, traveled_m: max(r.distance_m - p.remaining_m, 0), speed_mps: legSpeed,
                                   laneStage: lane, toStep_m: p.toStep_m)
    }

    /// The rail crossings, stop lines and signals between the car and the maneuver in the lane stage: LB-068 paints them
    /// on the road in the lane scene (`LaneStageLayers`); the chip stays out of the lane stage, except a tight vehicle limit (LB-087).
    var laneStageMarkers: [RoadWarning] { roadWarnings?.laneMarkers ?? [] }

    /// Once per fix (after the progress is published): a spoken alert for the chip's warning, if one is due and no turn
    /// prompt is near (`RoadWarningAnnouncer`).
    func announceRoadWarning(speed_mps: Double) {
        let s = roadWarnings
        // The stretch to be at the limit by, amber on the map, while a camera, police spot or lower limit is in view.
        let zone = s?.chip.flatMap { $0.kind.isSlowDown ? SlowDown.zone($0) : nil }
        if zone != spotZone { spotZone = zone; overlayVersion += 1 }
        guard let s, let p = progress, let ms = route?.maneuvers, p.step > 0, p.step < ms.count, !rerouting else { return }
        let traveled = max((route?.distance_m ?? 0) - p.remaining_m, 0)
        voice.announce(s, traveled_m: traveled, route: routeID, step: p.step, maneuvers: ms, features: route?.road_features, toStep_m: p.toStep_m,
                       legSpeed: legSpeed, speed_mps: speed_mps >= 0 ? speed_mps : legSpeed,
                       enabled: RoadWarningSettings.spoken, metric: voice.settings.metric(imperialCountry: RoadWarningSettings.imperial(country)),
                       measured_mps: speed_mps >= 0 ? speed_mps : nil)
    }

    /// A report where the car was at `date`, on the road of the route when it is on it. nil when there is no position.
    func report(_ kind: ReportKind, otherSide: Bool = false, at date: Date) -> String? {
        var snapped: GeoPoint?
        if navigating, Date().timeIntervalSince(date) < 2, let g = progress, g.offset_m < 30 { snapped = g.snappedPoint }
        return ReportStore.shared.add(kind, otherSide: otherSide, at: date, snapped: snapped)
    }

    /// Once per fix while driving: fetches what others reported, and asks "still there?" about one just passed, when nothing
    /// else is near: no turn within 15 seconds, no lane stage, no warning in view, nothing being said.
    func reportsTick(_ loc: CLLocation) {
        guard navigating || freeDrive else { return }
        let here = GeoPoint(loc.coordinate), store = ReportStore.shared
        store.refresh(here: here) {  // the line is only built when a fetch is due
            guard navigating, let r = route, let p = progress else { return [] }
            let line = r.geometry.coordinates.map { GeoPoint(latitude: $0[1], longitude: $0[0]) }
            let from = max(r.distance_m - p.remaining_m, 0)
            var d = 0.0, out: [GeoPoint] = []
            for i in line.indices.dropFirst() {
                d += RouteTracker.meters(line[i - 1], line[i])
                if d >= from { out.append(line[i]) }
            }
            return out
        }
        var quiet = !rerouting && loc.speed >= 0
        if navigating {
            if let s = roadWarnings { quiet = quiet && !s.laneStage && (s.chip == nil || s.distance_m > 400) }
            if let p = progress { quiet = quiet && p.toStep_m > max(loc.speed, 3) * StillThere.quietBeforeTurn_s } else { quiet = false }
        } else {
            quiet = quiet && freeAlert == nil
        }
        if let r = store.due(here: here, course: loc.course >= 0 ? loc.course : nil, quiet: quiet, country: country) { ReportVoice.shared.ask(r, model: self) }
    }
}

// MARK: chip

/// The slot under the maneuver card: the next warning, its sign and the distance to it. In the lane stage the lane cue keeps
/// the slot and the card's lane strip stays in view; only a tight vehicle limit comes through, as a one-line banner (LB-087).
struct RoadWarningSlot: View {
    var model: RouteModel
    var body: some View {
        if let s = model.roadWarnings, let w = s.chip {
            RoadWarningChip(warning: w, distance_m: s.distance_m, country: model.country, compact: s.compact)
                .transition(.opacity)
        }
    }
}

struct RoadWarningChip: View {
    var warning: RoadWarning
    var distance_m: Double
    var country: String
    /// Lane stage: one line, so the lane scene below keeps its room.
    var compact = false

    private var imperial: Bool { RoadWarningSettings.imperial(country) }
    private var accent: Theme.Token? { warning.emphasis == .tight || warning.emphasis == .exceeded ? Theme.stop : warning.emphasis == .avoided ? Theme.act : nil }

    var body: some View {
        if compact { banner } else { chip }
    }

    /// "Clearance 12′0″ · 2 in to spare" and the distance, on one line.
    private var banner: some View {
        HStack(spacing: 10) {
            WarningSign(warning: warning, us: RoadWarningSettings.usStyle(country), imperial: imperial).frame(width: 32, height: 32)
            (Text(RoadWarningText.title(warning, imperial: imperial)).font(Theme.Text.cue)
             + Text(RoadWarningText.spare(warning, imperial: imperial).map { " · \($0) to spare" } ?? "").font(Theme.Text.secondary).foregroundColor(Theme.stop.color))
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Text(distance_m < 15 ? "Now" : RoutePanel.distance(distance_m)).font(Theme.Text.cue.monospacedDigit())
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: Theme.Size.cardRadius))
        .overlay { RoundedRectangle(cornerRadius: Theme.Size.cardRadius).strokeBorder(Theme.stop.color, lineWidth: 2) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(RoadWarningText.title(warning, imperial: imperial)) in \(RoutePanel.distance(distance_m)). \(RoadWarningText.note(warning, imperial: imperial) ?? "")")
    }

    private var chip: some View {
        HStack(spacing: 12) {
            WarningSign(warning: warning, us: RoadWarningSettings.usStyle(country), imperial: imperial).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(RoadWarningText.title(warning, imperial: imperial)).font(Theme.Text.cue).lineLimit(1)
                if let note = RoadWarningText.note(warning, imperial: imperial) {
                    Text(note).font(Theme.Text.secondary).foregroundStyle(accent?.color ?? .secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Text(distance_m < 15 ? "Now" : RoutePanel.distance(distance_m)).font(Theme.Text.cue.monospacedDigit())
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: Theme.Size.cardRadius))
        .overlay { if let a = accent { RoundedRectangle(cornerRadius: Theme.Size.cardRadius).strokeBorder(a.color, lineWidth: 2) } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(RoadWarningText.title(warning, imperial: imperial)) in \(RoutePanel.distance(distance_m)). \(RoadWarningText.note(warning, imperial: imperial) ?? "")")
    }
}

enum RoadWarningText {
    static func title(_ w: RoadWarning, imperial: Bool) -> String {
        let v = w.value.map { RoadWarningFormat.sign(w.kind, $0, metric: !imperial) }
        switch w.kind {
        case .curve: return (w.emphasis == .tight ? "Sharp curve " : "Curve ") + w.detail
        case .stop: return w.detail == "all" ? "All-way stop" : "Stop sign"
        case .giveWay: return imperial ? "Yield" : "Give way"
        case .signals: return "Traffic signals"
        case .railCrossing: return imperial ? "Railroad crossing" : "Level crossing"
        case .calming: return ["table": "Speed table", "bump": "Speed bump", "chicane": "Chicane", "choker": "Road narrows"][w.detail] ?? "Speed hump"
        case .hazard: return w.detail.isEmpty ? "Hazard" : w.detail.replacingOccurrences(of: "_", with: " ").capitalized(with: nil)
        case .speedCamera: return "Speed camera" + (w.detail.isEmpty ? "" : " · \(w.detail)")
        case .speedDrop: return "Limit drops to \(w.limit ?? 0)"
        case .policeSeen: return "Police reported"
        case .roadReport: return (w.report?.kind.title ?? "Report") + (w.report.map { " · " + ReportText.short($0) } ?? "")
        case .schoolZone: return "School zone"
        case .height: return w.emphasis == .avoided ? "Low clearance avoided" : "Clearance \(v ?? "")"
        case .width: return w.emphasis == .avoided ? "Width limit avoided" : "Width limit \(v ?? "")"
        case .length: return w.emphasis == .avoided ? "Length limit avoided" : "Length limit \(v ?? "")"
        case .weight: return w.emphasis == .avoided ? "Weight limit avoided" : "Weight limit \(v ?? "")"
        case .axleLoad: return w.emphasis == .avoided ? "Axle limit avoided" : "Axle limit \(v ?? "")"
        }
    }

    /// Second line: how the vehicle fits a limit, or which road the route went around.
    static func note(_ w: RoadWarning, imperial: Bool) -> String? {
        if w.emphasis == .avoided { return "Route avoids \(w.road): \(w.detail)" }
        if let r = w.report { return ReportText.status(r, now: Date()) }
        if w.kind == .curve { return "Slow to \(RoadWarningFormat.speed(w.value ?? 0, metric: !imperial)) \(imperial ? "mph" : "km/h")" }
        if w.emphasis == .exceeded, let lim = w.value {  // free drive: the vehicle does not clear what is ahead
            return w.vehicleValue.map { "Your vehicle \(RoadWarningFormat.sign(w.kind, $0, metric: !imperial)) does not clear" } ?? "Limit \(RoadWarningFormat.sign(w.kind, lim, metric: !imperial))"
        }
        guard w.kind.isLimit, w.value != nil, let mine = w.vehicleValue else { return nil }
        let fmt = { (x: Double) in RoadWarningFormat.sign(w.kind, x, metric: !imperial) }
        if let spare = spare(w, imperial: imperial) { return "Tight: your vehicle \(fmt(mine)), \(spare) to spare" }
        return "Your vehicle \(fmt(mine))"
    }

    /// How much room a tight limit leaves ("2 in", "6 cm", "0.4 T"); nil when the limit is not tight.
    static func spare(_ w: RoadWarning, imperial: Bool) -> String? {
        guard w.kind.isLimit, w.emphasis == .tight, let lim = w.value, let mine = w.vehicleValue else { return nil }
        let room = lim - mine
        return w.kind == .height || w.kind == .width
            ? (imperial ? "\(Int((lim / 0.0254).rounded()) - Int((mine / 0.0254).rounded())) in" : "\(Int((room * 100).rounded(.down))) cm")  // inches as the two values are shown
            : RoadWarningFormat.sign(w.kind, room, metric: !imperial)
    }
}

// MARK: slow-down card

/// A camera, police spot or lower limit: what it is, how far and the limit there.
struct SlowDownRow: View {
    var warning: RoadWarning
    var distance_m: Double
    var model: RouteModel

    var body: some View {
        let country = model.country, us = RoadWarningSettings.usStyle(country), imperial = RoadWarningSettings.imperial(country)
        let t = SlowDownCardText.make(warning, distance_m: distance_m, speed_mps: model.speechSpeed,
                                      roadSpeed_mps: model.navigating ? model.legSpeed : model.speechSpeed ?? 0, margin: SpeedBadge.margin, now: Date())
        let distance = distance_m < 15 ? "Now" : RoutePanel.distance(distance_m)
        // Type, distance and limit. A report's age and count are for a car that is standing.
        let note = model.standingStill ? t.note : nil
        HStack(spacing: 10) {
            WarningSign(warning: warning, us: us, imperial: imperial).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(Theme.Text.cue)
                if let line = t.line { Text(line).font(Theme.Text.secondary.weight(t.over ? .bold : .regular)).foregroundStyle(t.over ? Theme.stop.color : .secondary) }
                if let note { Text(note).font(Theme.Text.minimum).foregroundStyle(.secondary) }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Text(distance).font(.system(size: 28, weight: .bold).monospacedDigit()).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .drivePanel(radius: Theme.Size.cardRadius)
        .overlay { if t.over { RoundedRectangle(cornerRadius: Theme.Size.cardRadius).strokeBorder(Theme.stop.color, lineWidth: 2) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(t, distance))
        .accessibilityIdentifier("slow-down-card")
    }

    private func spoken(_ t: SlowDownCardText, _ distance: String) -> String {
        let parts: [String?] = [t.title, "in " + distance, t.line, t.note]
        return parts.compactMap { $0 }.joined(separator: ". ")
    }
}

/// Report something on the road. Under way, a tap listens for one word (nothing to read or choose while moving); standing
/// still, it offers the five kinds. "Siri, report police in Lowbridge" does the same with no tap at all.
struct ReportButton: View {
    var model: RouteModel
    @State private var voice = ReportVoice.shared
    /// UI tests (`-uiReportPicker YES`): the picker is up although the simulated car is moving, and nothing asks for the microphone.
    static var testing: Bool { UserDefaults.standard.bool(forKey: "uiReportPicker") }
    @State private var picking = ReportButton.testing

    var body: some View {
        HStack(spacing: 8) {
            note
            Button {
                if voice.busy { voice.dismiss() }
                else if model.standingStill { picking = true }
                else { voice.report(model) }
            } label: {
                VStack(spacing: 0) {
                    Image(systemName: voice.busy ? "mic.fill" : "exclamationmark.bubble.fill").font(.title3)
                    Text("Report").font(.caption2.bold())
                }
                .foregroundStyle(voice.busy ? Color.white : Color.primary)
                .frame(width: 56, height: 56)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .background(voice.busy ? Theme.goFill.color : Theme.panel.color, in: .circle)
                .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Report on the road")
            .accessibilityShowsLargeContentViewer { Label("Report", systemImage: "exclamationmark.bubble.fill") }
            .accessibilityIdentifier("road-report")
        }
        .task(id: voice.state) {
            if case .said = voice.state { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { voice.dismiss() } }
        }
        .onChange(of: model.underWay) { _, moving in if moving && !Self.testing { picking = false } }
        .sheet(isPresented: $picking) {
            ReportPicker(country: model.country) { kind in picking = false; voice.file(model, kind, aloud: false) }
                .presentationDetents([.height(300)])
        }
    }

    @ViewBuilder private var note: some View {
        switch voice.state {
        case .idle: EmptyView()
        case .listening(let what):
            Text(what).font(Theme.Text.cue).lineLimit(2).padding(.horizontal, 12).frame(minHeight: Theme.Size.minTap)
                .background(.regularMaterial, in: .capsule)
        case .said(let what, let id):
            HStack(spacing: 6) {
                Text(what).font(Theme.Text.cue).lineLimit(3)
                if let id { Button("Undo") { ReportStore.shared.undo(id); voice.dismiss() }.minTap() }
            }
            .padding(.horizontal, 12).frame(minHeight: Theme.Size.minTap)
            .background(.regularMaterial, in: .rect(cornerRadius: Theme.Size.cardRadius))
        }
    }
}

/// The five kinds as large tiles, for a car that is standing.
struct ReportPicker: View {
    var country: String
    var pick: (ReportKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What do you see?").font(.title2.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 10)], spacing: 10) {
                ForEach(ReportKind.allCases.filter { ReportStore.offered($0, country: country) }, id: \.self) { k in
                    Button { pick(k) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: k.icon).font(.title)
                            Text(k.title).font(.subheadline.bold()).lineLimit(2).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, minHeight: 92)
                        .background(Theme.panel.color, in: .rect(cornerRadius: Theme.Size.cardRadius))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Size.cardRadius).strokeBorder(.secondary.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                }
            }
            Text(ReportServer.url == nil ? "Kept on this phone only." : "Shared with other drivers, without your name.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(16)
        // Ask for the microphone now, standing still, so that reporting by voice works later while moving.
        .task { if !ReportVoice.allowed && !ReportButton.testing { _ = await SpeechListener.authorize() } }
    }
}

extension ReportKind {
    var icon: String {
        switch self {
        case .police: "shield.lefthalf.filled"
        case .crash: "car.2.fill"
        case .hazard: "exclamationmark.triangle.fill"
        case .closed: "nosign"
        case .construction: "hammer.fill"
        }
    }
}

struct WarningSign: View {
    var warning: RoadWarning
    var us: Bool
    var imperial: Bool

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            ZStack { sign(s) }.frame(width: g.size.width, height: g.size.height)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func sign(_ s: CGFloat) -> some View {
        let ink = Theme.warnInk.color
        switch warning.kind {
        case .stop:
            Octagon().fill(Theme.warnRed.color).overlay(Octagon().stroke(Theme.warnFace.color, lineWidth: s * 0.05).padding(s * 0.05))
                .overlay(Text("STOP").font(.system(size: s * 0.26, weight: .heavy)).foregroundStyle(Theme.warnFace.color))
        case .giveWay:
            Triangle(down: true).fill(Theme.warnRed.color)
                .overlay(Triangle(down: true).fill(Theme.warnFace.color).padding(s * 0.17).offset(y: -s * 0.05))
        case .railCrossing where us:
            Circle().fill(Theme.warnYellow.color).overlay(Circle().stroke(ink, lineWidth: s * 0.05))
                .overlay(Crossbuck().stroke(ink, lineWidth: s * 0.07).padding(s * 0.2))
                .overlay(HStack(spacing: s * 0.3) { Text("R"); Text("R") }.font(.system(size: s * 0.22, weight: .heavy)).foregroundStyle(ink))
        case .speedCamera:
            RoundedRectangle(cornerRadius: s * 0.1).fill(us ? Theme.warnFace.color : Theme.warnBlue.color)
                .overlay(RoundedRectangle(cornerRadius: s * 0.1).stroke(us ? ink : Theme.warnFace.color, lineWidth: s * 0.05))
                .overlay(Image(systemName: "camera.fill").font(.system(size: s * 0.42)).foregroundStyle(us ? ink : Theme.warnFace.color))
        case .policeSeen:
            Circle().fill(Theme.warnBlue.color).overlay(Circle().stroke(Theme.warnFace.color, lineWidth: s * 0.05))
                .overlay(Image(systemName: "shield.lefthalf.filled").font(.system(size: s * 0.5)).foregroundStyle(Theme.warnFace.color))
        case .speedDrop where us:
            RoundedRectangle(cornerRadius: s * 0.08).fill(Theme.warnFace.color)
                .overlay(RoundedRectangle(cornerRadius: s * 0.08).stroke(ink, lineWidth: s * 0.05))
                .overlay(VStack(spacing: 0) {
                    Text("LIMIT").font(.system(size: s * 0.18, weight: .heavy))
                    Text("\(warning.limit ?? 0)").font(.system(size: s * 0.46, weight: .heavy))
                }.foregroundStyle(ink))
        case .speedDrop:
            Circle().fill(Theme.warnFace.color).overlay(Circle().stroke(Theme.warnRed.color, lineWidth: s * 0.12))
                .overlay(Text("\(warning.limit ?? 0)").font(.system(size: s * 0.38, weight: .heavy)).foregroundStyle(ink))
        case .schoolZone where us:
            Pentagon().fill(Theme.warnSchool.color).overlay(Pentagon().stroke(ink, lineWidth: s * 0.05))
                .overlay(glyph(s * 0.5).offset(y: s * 0.06))
        case .weight where us, .axleLoad where us, .length where us, .width where us:
            RoundedRectangle(cornerRadius: s * 0.08).fill(Theme.warnFace.color)
                .overlay(RoundedRectangle(cornerRadius: s * 0.08).stroke(ink, lineWidth: s * 0.05))
                .overlay(valueText(s).foregroundStyle(ink))
        case .height, .width, .length, .weight, .axleLoad:
            if us {  // low clearance: yellow diamond with the posted height
                Diamond().fill(Theme.warnYellow.color).overlay(Diamond().stroke(ink, lineWidth: s * 0.04))
                    .overlay(VStack(spacing: 0) { Image(systemName: "arrowtriangle.down.fill").font(.system(size: s * 0.12)); valueText(s); Image(systemName: "arrowtriangle.up.fill").font(.system(size: s * 0.12)) }.foregroundStyle(ink))
            } else {  // prohibitory circle with the limit
                Circle().fill(Theme.warnFace.color).overlay(Circle().stroke(Theme.warnRed.color, lineWidth: s * 0.12))
                    .overlay(valueText(s).foregroundStyle(ink))
            }
        default:
            if us {
                Diamond().fill(Theme.warnYellow.color).overlay(Diamond().stroke(ink, lineWidth: s * 0.04)).overlay(glyph(s * 0.42))
            } else {
                Triangle(down: false).fill(Theme.warnFace.color).overlay(Triangle(down: false).stroke(Theme.warnRed.color, lineWidth: s * 0.1))
                    .overlay(glyph(s * 0.34).offset(y: s * 0.08))
            }
        }
    }

    private func valueText(_ s: CGFloat) -> some View {
        Text(warning.value.map { RoadWarningFormat.sign(warning.kind, $0, metric: !imperial) } ?? "!")
            .font(.system(size: s * 0.2, weight: .heavy)).minimumScaleFactor(0.5).lineLimit(1).padding(.horizontal, s * 0.12)
    }

    @ViewBuilder private func glyph(_ size: CGFloat) -> some View {
        let ink = Theme.warnInk.color
        switch warning.kind {
        case .roadReport:
            Image(systemName: warning.report?.kind.icon ?? "exclamationmark").font(.system(size: size * 0.75, weight: .bold)).foregroundStyle(ink)
        case .signals:
            VStack(spacing: size * 0.06) {
                Circle().fill(Theme.warnRed.color); Circle().fill(Theme.warnYellow.color); Circle().fill(Color(Theme.signGreen.ui))
            }
            .padding(size * 0.08).frame(width: size * 0.42, height: size)
            .background(ink, in: .rect(cornerRadius: size * 0.12))
        case .curve:
            Image(systemName: warning.detail == "left" ? "arrow.turn.up.left" : "arrow.turn.up.right").font(.system(size: size * 0.8, weight: .bold)).foregroundStyle(ink)
        case .railCrossing:
            Image(systemName: "train.side.front.car").font(.system(size: size * 0.7, weight: .bold)).foregroundStyle(ink)
        case .calming:
            BumpShape().fill(ink).frame(width: size, height: size * 0.4)
        case .schoolZone:
            Image(systemName: "figure.and.child.holdinghands").font(.system(size: size * 0.8, weight: .bold)).foregroundStyle(ink)
        case .hazard where warning.detail == "animal_crossing":
            Image(systemName: "hare.fill").font(.system(size: size * 0.8)).foregroundStyle(ink)
        default:
            Image(systemName: "exclamationmark").font(.system(size: size * 0.85, weight: .black)).foregroundStyle(ink)
        }
    }
}

private struct Diamond: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY)); p.closeSubpath() }
    }
}

private struct Triangle: Shape {
    var down: Bool
    func path(in r: CGRect) -> Path {
        let h = r.width * 0.866, top = r.midY - h / 2, bottom = r.midY + h / 2
        return Path { p in
            if down { p.move(to: CGPoint(x: r.minX, y: top)); p.addLine(to: CGPoint(x: r.maxX, y: top)); p.addLine(to: CGPoint(x: r.midX, y: bottom)) }
            else { p.move(to: CGPoint(x: r.midX, y: top)); p.addLine(to: CGPoint(x: r.maxX, y: bottom)); p.addLine(to: CGPoint(x: r.minX, y: bottom)) }
            p.closeSubpath()
        }
    }
}

private struct Octagon: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            for i in 0..<8 {
                let a = (Double(i) * 45 + 22.5) * .pi / 180
                let pt = CGPoint(x: r.midX + r.width / 2 * cos(a), y: r.midY + r.height / 2 * sin(a))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            p.closeSubpath()
        }
    }
}

private struct Pentagon: Shape {  // US school sign: a house shape
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.4))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.4)); p.closeSubpath()
        }
    }
}

private struct Crossbuck: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)) }
    }
}

private struct BumpShape: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height)); p.closeSubpath() }
    }
}

// MARK: Overview (route sheet)

/// Overview, before Start: what the route meets, as small signs with counts, and the vehicle limits it fits under or
/// had to go around, highlighted (the route's own warning messages are listed just above).
struct RouteWarningSummary: View {
    var model: RouteModel

    var body: some View {
        let ws = model.roadWarningList, country = model.country, us = RoadWarningSettings.usStyle(country), imperial = RoadWarningSettings.imperial(country)
        let limits = ws.filter { $0.kind.isLimit && $0.emphasis != .avoided }
        let counts = Dictionary(grouping: ws.filter { !$0.kind.isLimit }, by: \.kind)
        let kinds = RoadWarning.Kind.allCases.filter { $0 != .speedDrop && counts[$0] != nil }
        if !ws.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(limits) { w in
                        HStack(spacing: 6) {
                            WarningSign(warning: w, us: us, imperial: imperial).frame(width: 30, height: 30)
                            Text(w.emphasis == .tight ? "Tight" : "Fits").font(Theme.Text.minimum.bold())
                                .foregroundStyle(w.emphasis == .tight ? Theme.stop.color : .secondary)
                        }
                        .padding(4)
                        .overlay { if w.emphasis == .tight { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.stop.color, lineWidth: 1.5) } }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(RoadWarningText.title(w, imperial: imperial)). \(RoadWarningText.note(w, imperial: imperial) ?? "")")
                    }
                    ForEach(kinds, id: \.self) { k in
                        HStack(spacing: 4) {
                            WarningSign(warning: counts[k]![0], us: us, imperial: imperial).frame(width: 26, height: 26)
                            Text("\(counts[k]!.count)").font(Theme.Text.minimum.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(counts[k]!.count) \(RoadWarningText.title(counts[k]![0], imperial: imperial))")
                    }
                }
            }
        }
    }
}

// MARK: settings

/// Settings > Road warnings: spoken alerts, and speed camera alerts (only where the country allows them).
struct RoadWarningSettingsSection: View {
    var country: String
    @AppStorage(RoadWarningSettings.spokenKey) private var spoken = true
    @AppStorage(RoadWarningSettings.camerasKey) private var cameras = ""
    @State private var reports = ReportStore.shared
    @AppStorage(ReportStore.askKey) private var ask = true

    var body: some View {
        let legal = SpeedCameraAlerts.legality(country)
        Section("Road warnings") {
            Toggle("Spoken road warnings", isOn: $spoken)
            Text("Rail crossings, hazards, school zones, speed cameras, lower speed limits, drivers' reports and your vehicle's limits are said aloud when no turn instruction is near. Mute on the guidance card silences them too.")
                .font(.footnote).foregroundStyle(.secondary)
            Toggle("Speed camera alerts", isOn: Binding(
                get: { SpeedCameraAlerts.enabled(country: country, setting: RoadWarningSettings.cameraSetting) },
                set: { cameras = $0 ? "on" : "off" }))
                .disabled(legal == .banned || legal == .dangerZonesOnly)
            Text(cameraNote(legal)).font(.footnote).foregroundStyle(.secondary)
            if country == "US" {
                Text("Cameras come from OpenStreetMap and the open data of Chicago (www.cityofchicago.org, modified; the City makes no claim as to its accuracy), Montgomery County, MD and Baltimore. Lists can be out of date, and most places have none.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        Section("Road reports") {
            Text("Say \u{201C}Siri, report police in Lowbridge\u{201D}, or tap Report: police, crash, hazard, road closed or construction. A report shows its age and whether others agree, and expires by itself. It is never checked by us and never changes your route.")
                .font(.footnote).foregroundStyle(.secondary)
            Text(ReportServer.url == nil ? "No report server is set up: you only see your own reports, on this phone."
                 : "Reports are shared with other drivers: the kind, place, heading and time, with no name or account.")
                .font(.footnote).foregroundStyle(.secondary)
            Toggle("Ask me if a report is still there", isOn: $ask)
            Text("Said aloud after you pass one, only when no turn is near. Answer yes or no, or say nothing.")
                .font(.footnote).foregroundStyle(.secondary)
            if !ReportVoice.allowed {
                Button("Allow the microphone for reports") { Task { _ = await SpeechListener.authorize() } }
            }
            Button("Delete my reports from this phone", role: .destructive) { reports.clear() }
                .disabled(reports.own.isEmpty)
        }
    }

    private func cameraNote(_ l: SpeedCameraAlerts.Legality) -> String {
        switch l {
        case .allowed: "Legal in this region (\(country)). Turn off to hide them."
        case .banned: "Not allowed in this region (\(country)): speed camera alerts stay off."
        case .dangerZonesOnly: "This region (\(country)) allows only danger-zone alerts, not camera locations: speed camera alerts stay off."
        case .unknown: "Off by default: the rules for this region (\(country)) are not in Lowbridge's table. Check local law before turning them on."
        }
    }
}
