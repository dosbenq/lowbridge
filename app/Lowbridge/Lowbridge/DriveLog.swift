import CoreLocation
import Foundation
import LowbridgeGuidance
import LowbridgePlaces
import LowbridgeSearch
import Observation

/// Drive history: the drives kept on this iPhone (Application Support/drives/, left out of backups, never sent anywhere). The
/// rules for what a drive is are in LowbridgeGuidance (DriveLog.swift, tested there); this feeds them the app's fixes, names the
/// two ends and holds the list the screens read. Not the learned junction turns, which are `DrivingHistoryStore`.
@MainActor @Observable
final class DriveLogStore {
    static let shared = DriveLogStore()
    static let enabledKey = "saveDrives"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Newest first. Empty until `load`.
    private(set) var drives: [DriveRecord] = []
    /// The drive that the last arrival ended, for the link on the arrival card.
    private(set) var arrival: DriveRecord?
    @ObservationIgnored private var recorder = DriveRecorder()
    @ObservationIgnored private var savedAt = 0.0
    @ObservationIgnored private let files: DriveFiles

    private init() {
        var dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)) ?? URL.documentsDirectory
        dir.append(path: "drives", directoryHint: .isDirectory)
        if let demo = UITestHooks.drivesFolder { dir = demo }  // UI tests: a folder of made-up drives, never the real one
        files = DriveFiles(folder: dir)
        recorder = files.loadCurrent() ?? DriveRecorder()  // the app was killed mid-drive
        settle(idle_s: recorder.config.endAfter_s)
    }

    /// Every believed real fix, after guidance has seen it (`RouteModel.fix`).
    func fix(_ loc: CLLocation, model: RouteModel) {
        if arrival != nil && !(model.navigating && model.arrivalSession.latched) { arrival = nil }
        guard Self.enabled, !SimDrive.shared.active, !GPXDrive.shared.active, !WalkSession.shared.walking else { return }
        let arrived = model.navigating && model.arrivalSession.latched
        let sample = DriveSample(time: loc.timestamp.timeIntervalSince1970, lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                 speed_mps: loc.speed >= 0 ? loc.speed : nil, accuracy_m: loc.horizontalAccuracy, limit_mps: Self.overAbove(model.speedBadge))
        if let done = recorder.add(sample, canStart: (model.navigating || model.freeDrive) && !arrived) { keep(done) }
        if arrived, var done = recorder.finish() {
            if let d = model.destination { done.to = DriveEnd(lat: d.latitude, lon: d.longitude, name: model.destinationName) }
            arrival = keep(done)
            files.clearCurrent()
            return
        }
        if recorder.isRecording, sample.time - savedAt >= 30 { savedAt = sample.time; files.saveCurrent(recorder) }
    }

    /// The red-speed rule of the badge, in m/s; nil where nothing is posted.
    private static func overAbove(_ badge: SpeedBadge?) -> Double? {
        guard let b = badge, let limit = b.limit, !b.inferred else { return nil }
        return Double(limit + SpeedBadge.margin) / (b.unit == "mph" ? 2.236936 : 3.6)
    }

    /// Ends a drive that has not been at driving speed for `idle_s`: nothing more may come to end it.
    private func settle(idle_s: Double) {
        guard let last = recorder.lastDriving, Date().timeIntervalSince1970 - last >= idle_s else { return }
        if let done = recorder.finish() { keep(done) }
        files.clearCurrent()
    }

    /// The app is leaving the front.
    func checkpoint() { if recorder.isRecording { files.saveCurrent(recorder) } }

    /// The list, for a screen that is opening. A drive just parked is ended so that it is in it.
    func load() {
        settle(idle_s: 90)
        drives = files.all()
    }

    /// Names the ends, guesses the purpose and saves.
    @discardableResult private func keep(_ record: DriveRecord) -> DriveRecord {
        var r = record
        r.from = Self.named(r.from)
        r.to = Self.named(r.to)
        r.guessPurpose()
        files.save(r)
        drives.removeAll { $0.id == r.id }
        drives.insert(r, at: 0)
        drives.sort { $0.start > $1.start }
        Task { await address(r.id) }
        return r
    }

    /// Home or Work within 300 m, else a favourite within 150 m.
    private static func named(_ e: DriveEnd) -> DriveEnd {
        var e = e
        let places = PlacesStore.shared.places, here = CLLocation(latitude: e.lat, longitude: e.lon)
        func within(_ p: Place?, _ m: Double) -> Bool { p.map { here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon)) <= m } ?? false }
        if within(places.home, 300) { e.saved = "home"; e.name = "Home" }
        else if within(places.work, 300) { e.saved = "work"; e.name = "Work" }
        else if e.name?.isEmpty ?? true, let f = places.favourites.first(where: { within($0, 150) }) { e.name = f.name }
        return e
    }

    /// Puts an address on an end that is no saved place, from the search data on the phone (the same lookup as a dropped pin).
    private func address(_ id: String) async {
        guard let r = drives.first(where: { $0.id == id }) else { return }
        let finder = await PlaceSearch.shared.ready()
        var names: [String?] = []
        for end in [r.from, r.to] {
            guard end.name?.isEmpty ?? true else { names.append(nil); continue }
            let c = LowbridgeSearch.Coordinate(lat: end.lat, lon: end.lon)
            let d = await withinSeconds(6) { await finder.describe(at: c, withinM: 150) } ?? finder.locality(at: c)
            names.append(d.line() ?? d.town.map { "Near \($0)" })
        }
        change(id) { if let n = names[0] { $0.from.name = n }; if let n = names[1] { $0.to.name = n } }
    }

    private func change(_ id: String, _ edit: (inout DriveRecord) -> Void) {
        guard let i = drives.firstIndex(where: { $0.id == id }) else { return }
        edit(&drives[i])
        files.save(drives[i])
        if arrival?.id == id { arrival = drives[i] }
    }

    func setPurpose(_ purpose: DrivePurpose, of id: String) { change(id) { $0.purpose = purpose; $0.purposeByDriver = true } }

    func delete(_ id: String) {
        files.delete(id)
        drives.removeAll { $0.id == id }
        if arrival?.id == id { arrival = nil }
        if DrivePreview.shared.record?.id == id { DrivePreview.shared.close() }
    }

    func deleteAll() {
        recorder.discard()
        files.deleteAll()
        drives = []; arrival = nil
        DrivePreview.shared.close()
    }

    /// The switch was turned off: the drive under way is not saved. What is already saved stays until deleted.
    func stopRecording() { recorder.discard(); files.clearCurrent() }
}

/// One saved drive drawn on the main map.
@MainActor @Observable
final class DrivePreview {
    static let shared = DrivePreview()
    private(set) var record: DriveRecord?
    @ObservationIgnored private(set) var line: [CLLocationCoordinate2D] = []

    func show(_ r: DriveRecord, model: RouteModel) {
        line = DriveLine.decode(r.line).map { .init(latitude: $0.lat, longitude: $0.lon) }
        record = r
        if !line.isEmpty { model.camera = CameraCommand(id: (model.camera?.id ?? 0) + 1, coords: line) }
        model.overlayVersion += 1
    }

    func close() {
        guard record != nil else { return }
        record = nil; line = []
        RouteModel.shared.overlayVersion += 1
    }
}
