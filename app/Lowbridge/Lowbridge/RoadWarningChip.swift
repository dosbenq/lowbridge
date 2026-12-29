import CoreLocation
import LowbridgeEngine
import LowbridgeGuidance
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

/// The police spots the driver saved (SlowDownSpots.swift), in Application Support, left out of backups. Nothing is sent anywhere.
@MainActor @Observable final class PoliceReportStore {
    static let shared = PoliceReportStore()
    private(set) var reports: PoliceReports
    private(set) var version = 0
    /// The newest position, for the button.
    @ObservationIgnored private var fix: (location: CLLocation, at: Date)?
    @ObservationIgnored private var cached: (version: Int, minute: Int, spots: [PoliceSpot])?
    private let url = URL.applicationSupportDirectory.appending(path: "police-reports.json")

    private init() { reports = PoliceReports.load(url) }

    /// Not offered where camera warnings are not allowed.
    static func offered(_ country: String) -> Bool { ![.banned, .dangerZonesOnly].contains(SpeedCameraAlerts.legality(country)) }

    func note(_ loc: CLLocation) { fix = (loc, Date()) }
    var lastFix: CLLocation? { fix.flatMap { Date().timeIntervalSince($0.at) < 15 ? $0.location : nil } }

    func spots(country: String) -> [PoliceSpot] {
        guard Self.offered(country) else { return [] }
        let now = Date(), minute = Int(now.timeIntervalSinceReferenceDate / 60)
        if let c = cached, c.version == version, c.minute == minute { return c.spots }
        let s = reports.spots(now: now)
        cached = (version, minute, s)
        return s
    }

    func add(at p: GeoPoint, course: Double?) -> UUID {
        let id = reports.add(at: p, course: course, now: Date()).id
        changed()
        return id
    }
    func otherSide(_ id: UUID) { reports.setOtherSide(id, true); changed() }
    func remove(_ id: UUID) { reports.remove(id); changed() }
    func clear() { reports.clear(); changed() }

    private func changed() {
        version += 1
        var dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try reports.save(url)
            var file = url, rv = URLResourceValues(); rv.isExcludedFromBackup = true
            try file.setResourceValues(rv)
        } catch { NSLog("POLICE_REPORTS not saved: %@", "\(error)") }
    }
}

@MainActor private enum RoadWarningCache {
    static var key: (route: Int, vehicle: VehicleProfile, cameras: Bool, police: Int)?
    static var warnings: [RoadWarning] = []
}

extension RouteModel {
    /// The speed of the newest fix, m/s; nil when it says none. Read with `here`, which moves with every fix, so a view follows it.
    private var fixSpeed: Double? {
        _ = here
        return PoliceReportStore.shared.lastFix.flatMap { $0.speed >= 0 ? $0.speed : nil }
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
        let police = PoliceReportStore.shared
        if let k = RoadWarningCache.key, k.route == routeID, k.vehicle == vehicle, k.cameras == cams, k.police == police.version { return RoadWarningCache.warnings }
        var spots = police.spots(country: country)
        var all = UITestHooks.demoWarnings(route: r, police: &spots)
        all += RoadWarnings.all(route: r, vehicle: vehicle.request, cameras: cams, police: spots, listed: CameraList.bundled)
        RoadWarningCache.warnings = all.sorted { $0.at_m < $1.at_m }
        RoadWarningCache.key = (routeID, vehicle, cams, police.version)
        return RoadWarningCache.warnings
    }

    /// The leg's route speed: the road's speed class, for the look-ahead (shorter in town, longer on highways) and the voice.
    var legSpeed: Double {
        guard let ms = route?.maneuvers, let p = progress, p.step > 0, p.step < ms.count else { return 0 }
        let prev = ms[p.step - 1]
        return prev.duration_s > 0 ? prev.distance_m / prev.duration_s : 0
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

    /// The police button: saves where the car is and which way it is heading. nil when there is no position yet.
    func reportPolice() -> UUID? {
        guard let loc = PoliceReportStore.shared.lastFix else { return nil }
        var p = GeoPoint(loc.coordinate)
        if navigating, let g = progress, g.offset_m < 30 { p = g.snappedPoint }  // on the road, not beside it
        return PoliceReportStore.shared.add(at: p, course: loc.course >= 0 && loc.speed > 2 ? loc.course : nil)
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
        case .policeSeen: return "Police seen before"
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
        // Type, distance and limit. A saved spot's history is for a car that is standing; which side it is on is always said.
        let note = model.standingStill || warning.otherSide ? t.note : nil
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

/// One tap: "police are here". For a few seconds after it, the spot can be taken back; standing still, also moved across the road.
struct PoliceReportButton: View {
    var model: RouteModel
    @State private var saved: UUID?
    @State private var across = false
    @State private var taps = 0

    var body: some View {
        if PoliceReportStore.offered(model.country) {
            HStack(spacing: 8) {
                if taps > 0 { note }
                Button {
                    saved = model.reportPolice(); across = false; taps += 1
                } label: {
                    VStack(spacing: 0) {
                        Image(systemName: "shield.lefthalf.filled").font(.title3)
                        Text("Police").font(.caption2.bold())
                    }
                    .foregroundStyle(.primary)
                    .frame(width: 56, height: 56)
                    .background(Theme.panel.color, in: .circle)
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                    .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Save a police spot here")
                .accessibilityIdentifier("police-report")
            }
            .task(id: taps) { if taps > 0 { try? await Task.sleep(for: .seconds(model.standingStill ? 8 : 5)); if !Task.isCancelled { taps = 0 } } }
        }
    }

    @ViewBuilder private var note: some View {
        HStack(spacing: 4) {
            if let id = saved {
                Text(across ? "Saved, other side" : "Saved").font(Theme.Text.cue)
                if !across && model.standingStill {
                    Button("Other side") { PoliceReportStore.shared.otherSide(id); across = true }.minTap()
                }
                Button("Undo") { PoliceReportStore.shared.remove(id); taps = 0 }.minTap()
            } else {
                Text("No position yet").font(Theme.Text.cue)
            }
        }
        .padding(.horizontal, 12).frame(minHeight: Theme.Size.minTap)
        .background(.regularMaterial, in: .capsule)
    }
}

// MARK: signs

/// A small road sign in the local style: US diamonds, octagon and crossbuck disc; elsewhere red-bordered triangles and circles.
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
    @State private var police = PoliceReportStore.shared

    var body: some View {
        let legal = SpeedCameraAlerts.legality(country)
        Section("Road warnings") {
            Toggle("Spoken road warnings", isOn: $spoken)
            Text("Rail crossings, hazards, school zones, speed cameras, lower speed limits, your police spots and your vehicle's limits are said aloud when no turn instruction is near. Mute on the guidance card silences them too.")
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
        if PoliceReportStore.offered(country) {
            Section("Police spots") {
                Text("Tap Police while driving to save where you saw them. A later drive past that place, the same way, warns you as your own memory: Lowbridge has no live police reports. Kept on this phone only, for 180 days.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("Clear \(police.reports.all.count) saved spots", role: .destructive) { police.clear() }
                    .disabled(police.reports.all.isEmpty)
            }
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
