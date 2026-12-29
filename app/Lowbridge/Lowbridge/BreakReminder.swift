import CoreLocation
import Foundation
import LowbridgeAlongRoute
import LowbridgeEngine
import LowbridgeGuidance

// Break reminders on long drives (docs/product/break-reminders.md): spoken only, nothing on the driving screen. When a
// reminder is owed, the wording and what counts as a quiet moment are in app/Guidance (BreakReminder.swift, tested there).
// This file feeds the clock, looks up the exits ahead when one is owed, and says it.

@MainActor final class BreakReminder {
    static let shared = BreakReminder()
    static let key = "breakReminders"  // Bool, default on (Settings > Voice)
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key) }
    private static let clockKey = "breakClock"
    /// `-breakAfter 60`: a demo need not drive for two hours.
    private let every_s: Double = {
        let s = UserDefaults.standard.double(forKey: "breakAfter")
        return s > 0 ? s : BreakClock.every_s
    }()
    /// How long the exits are waited for before the reminder goes without a stop, and the pause between two lookups.
    private static let lookup_s = 30.0
    /// A list of exits this far behind the car is looked up again.
    private static let stale_m = 8000.0

    private var clock: BreakClock
    private var now = 0.0      // the newest fix's time
    private var savedAt = 0.0
    private struct Ahead { var routeID: Int; var fromM: Double; var exits: [BreakExit] }
    private var found: Ahead?
    private var task: Task<Void, Never>?
    private var token: CancelToken?
    private var asked = (routeID: -1, fromM: 0.0, at: 0.0)

    private init() {
        clock = UserDefaults.standard.data(forKey: Self.clockKey).flatMap { try? JSONDecoder().decode(BreakClock.self, from: $0) } ?? BreakClock()
    }

    /// Once per real fix on a drive (a route or free drive).
    func note(_ loc: CLLocation) {
        now = loc.timestamp.timeIntervalSince1970
        clock.note(at: now, speed_mps: loc.speed, accuracy_m: loc.horizontalAccuracy)
        if abs(now - savedAt) >= 60 { save() }
    }

    /// Times only, no position: a relaunch or a new route does not start the clock over.
    private func save() {
        savedAt = now
        if let d = try? JSONEncoder().encode(clock) { UserDefaults.standard.set(d, forKey: Self.clockKey) }
    }

    /// Once per fix on the route, after the turn prompt and the road warnings of the same fix.
    func onRoute(_ model: RouteModel, progress p: GuidanceProgress) {
        guard Self.enabled, clock.due(at: now, every_s: every_s), !model.voice.muted,
              let r = model.route, let ms = model.route?.maneuvers, p.step > 0, p.step < ms.count,
              !p.arrived, !model.arrivalSession.latched, !model.rerouting, !model.lostRoute,
              model.routeIsPartial || p.remaining_s >= BreakMoment.nearEnd_s else { return }  // nearly there: that is the break
        let done = max(r.distance_m - p.remaining_m, 0)
        guard let found, found.routeID == model.routeID, done - found.fromM < Self.stale_m else { return lookAhead(model, doneM: done) }
        guard model.fasterRoute == nil, model.fasterWaiting == nil, model.laneStage == nil, model.laneCue == nil,
              let speed = model.speechSpeed else { return }  // never over a question, or while there are lanes to take
        let step = VoicePrompt.spokenStep(ms, from: p.step)
        let toStep = p.toStep_m + ms[p.step..<step].reduce(0) { $0 + $1.distance_m }
        guard BreakMoment.quiet(toStep_m: toStep, driven_m: ms[p.step - 1].distance_m - p.toStep_m, legSpeed: model.legSpeed,
                                speed_mps: speed, warning_m: Self.nearestWarning(model.roadWarnings, doneM: done)) else { return }
        let stop = BreakStop.pick(found.exits, doneM: done, speed_mps: speed)
        var seconds = 0.0
        if let stop {
            seconds = ExitTiming.seconds(ms.map { (distance_m: $0.distance_m, duration_s: $0.duration_s) }, fromM: done, toM: stop.along_m)
            if p.remaining_s > 60, let arrival = model.arrival {  // the pace the arrival time assumes, as the exit list does
                seconds *= min(max(arrival.timeIntervalSinceNow / p.remaining_s, 0.8), 1.8)
            }
        }
        say(model, stop: stop, stop_s: seconds)
    }

    /// Free drive: no route, so no stop to name.
    func freeDrive(_ model: RouteModel, warnings: RoadWarnings.Selection, speed_mps: Double) {
        guard Self.enabled, clock.due(at: now, every_s: every_s), !model.voice.muted,
              BreakMoment.clear(Self.nearestWarning(warnings, doneM: 0), speed_mps: speed_mps) else { return }
        say(model, stop: nil, stop_s: 0)
    }

    /// The route is over: a lookup for it is of no use. The clock runs on.
    func routeEnded() {
        token?.cancel(); task?.cancel(); task = nil; found = nil
        asked = (-1, 0, 0)
    }

    private func say(_ model: RouteModel, stop: BreakExit?, stop_s: Double) {
        let text = BreakText.line(driving_s: clock.driving_s(at: now), stop: stop, stop_s: stop_s)
        guard model.voice.ask(text, room_s: BreakMoment.talk_s + 2) else { return }  // something else is being said: a later fix
        clock.reminded(at: now)
        found = nil
        save()
    }

    private static func nearestWarning(_ s: RoadWarnings.Selection?, doneM: Double) -> Double? {
        s?.inView.filter { RoadWarningAnnouncer.spoken.contains($0.kind) || $0.emphasis != .normal }
            .map { $0.at_m - doneM }.filter { $0 > 0 }.min()
    }

    /// The exits of the next 30 miles (the "Along your route" sheet's own lookup). With no data or no signal, or an answer that
    /// takes too long, the reminder goes without a stop.
    private func lookAhead(_ model: RouteModel, doneM: Double) {
        let id = model.routeID, since = now - asked.at
        if task != nil {
            guard asked.routeID != id || since >= Self.lookup_s else { return }
            token?.cancel(); task?.cancel(); task = nil
            if asked.routeID == id { found = Ahead(routeID: id, fromM: doneM, exits: []); return }
        } else if asked.routeID == id, since >= 0, since < Self.lookup_s { return }
        guard let a = model.alongRoute, let e = model.engine else { return }
        let tok = CancelToken()
        token = tok
        asked = (id, a.from_m, now)
        task = Task { [weak self] in
            let out = await PlaceSearch.shared.exitStops(.init(route: a.route, request: a.request, from_m: a.from_m, engine: e), cancel: tok)
            guard let self, !Task.isCancelled, !tok.isCancelled else { return }
            var exits: [BreakExit] = []
            if case .exits(let list) = out { exits = list.map(BreakExit.init) }
            self.found = Ahead(routeID: id, fromM: a.from_m, exits: exits)
            self.task = nil
        }
    }
}

extension BreakExit {
    init(_ s: ExitStops) {
        let kinds = Set(s.places.map(\.kind))
        self.init(along_m: s.exit.along_m, number: s.exit.number, serviceArea: s.exit.isServiceArea,
                  rest: kinds.contains(.rest), gas: kinds.contains(.fuel), food: kinds.contains(.food))
    }
}
