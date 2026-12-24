import AVFoundation
import CoreLocation
import Foundation
import LowbridgeEngine
import LowbridgeTripPlanner
import os
import LowbridgeVoice
import Observation
import QuartzCore

/// LB-065: speak a trip, see a plan, tap Go.
///
///     mic -> on-device speech (SpeechListener) -> sentence -> on-device model + rules (LowbridgeVoice) -> TripRequest
///         -> solver (LowbridgeTripPlanner, on the search queue) -> plan card (Go / Edit) -> spoken read-back of the engine's plan
///
/// Speech gives the destination, the stops (searched along the route) and explicit times; avoid options, vehicle and origin
/// come from the app's own settings (issue 115). The model only fills the request: places, order, times and feasibility are the
/// engine's. When the model is unavailable or the sentence cannot be parsed, a card says so and Edit / Enter trip opens manual entry.
@MainActor @Observable
final class VoicePlanner {
    static let shared = VoicePlanner()

    struct Card: Identifiable {
        let id = UUID()
        var heard: String
        var request: TripRequest
        var plan: Plan
        var readBack: String?
        /// Something asked for that the plan does not have.
        var warning: String?
    }
    struct Fallback {
        var title: String
        var message: String
        var heard: String?
        /// Parse failures can be retried by voice; a missing model or permission cannot.
        var canRetry: Bool
    }
    enum Phase { case idle, listening(String), working(String), card(Card), fallback(Fallback) }

    /// Speech end to plan shown, in ms (debug and device measurement; see `-voiceText` and `-voiceRuns` in `launchArguments`).
    struct Latency: Equatable {
        var run = 1
        var model = ""
        var parse_ms = 0.0, solve_ms = 0.0, render_ms = 0.0
        var total_ms: Double { parse_ms + solve_ms + render_ms }
    }

    var phase = Phase.idle
    /// The manual entry sheet is up, prefilled with `draft`.
    var showManual = false
    var draft = ManualDraft()
    private(set) var latency: Latency?

    private let listener = SpeechListener()
    private var task: Task<Void, Never>?
    private var solving: CancelToken?  // stops the road downloads and searches of a plan no longer wanted
    private var scripted: ScriptedTripModel?  // -voiceModelAnswer: stands in for the model in the simulator
    private var marks = (end: 0.0, parsed: 0.0, solved: 0.0)
    private var awaitingShown: UUID?
    private var spoken = Set<UUID>()
    private var run = 1

    var isActive: Bool { if case .idle = phase { return false }; return true }
    var isListening: Bool { if case .listening = phase { return true }; return false }

    // MARK: mic

    func micTapped() {
        if isListening { listener.stop(); return }  // Done: the sentence ends now
        task?.cancel()
        task = Task { await begin() }
    }

    private func begin() async {
        listener.cancel()
        // Check the model first: no point in listening to a sentence that cannot be read.
        if scripted == nil, case .unavailable(let why) = VoiceModel.status { return unavailable(why) }
        phase = .listening("")
        let denied = await SpeechListener.authorize()
        if Task.isCancelled { return }  // cancelled while iOS was asking
        if let f = denied { return fail("Cannot listen", f.message) }
        do {
            try listener.start(partial: { [weak self] t in if self?.isListening == true { self?.phase = .listening(t) } },
                               end: { [weak self] t in self?.speechEnded(t) })
        } catch let f as SpeechListener.Failure { fail("Cannot listen", f.message) } catch { fail("Cannot listen", "\(error)") }
    }

    private func speechEnded(_ text: String) {
        let t0 = CACurrentMediaTime()  // speech end: the Done tap, the recognizer's final result, or 1.6 s of silence
        guard !text.isEmpty else { return fail("I did not hear anything", "Tap the microphone and say where you want to go.", canRetry: true) }
        task?.cancel()
        task = Task { await plan(text: text, speechEnd: t0) }
    }

    func dismiss() {
        task?.cancel(); listener.cancel(); solving?.cancel()
        phase = .idle; showManual = false
    }

    // MARK: pipeline

    private func fail(_ title: String, _ message: String, heard: String? = nil, canRetry: Bool = false) {
        phase = .fallback(Fallback(title: title, message: message, heard: heard, canRetry: canRetry))
        NSLog("VOICE_FALLBACK %@: %@", title, message)
    }

    private func unavailable(_ why: String) {
        fail("Voice planning is not available", why + " Enter the trip yourself instead.")
    }

    private var model: TripModel? { scripted ?? VoiceModel.onDevice() }
    private var modelName: String { scripted != nil ? "scripted" : "on-device" }

    /// A typed sentence takes the same path as a spoken one, from "speech end" on (simulator and measurement runs).
    func plan(text: String, speechEnd t0: CFTimeInterval = CACurrentMediaTime()) async {
        marks = (t0, 0, 0); phase = .working(text)
        guard let model, scripted != nil || VoiceModel.status == .available else {
            if case .unavailable(let why) = VoiceModel.status { return unavailable(why) }
            return unavailable("The on-device model is not available.")
        }
        let parsed: ParsedTrip
        let request: TripRequest
        do {
            parsed = try await NarrowParser.parse(text, model: model)
            request = try TripRequest.fromSpoken(parsed.data, avoid: appAvoid)
        } catch let e as VoiceParseError {
            if Task.isCancelled { return }
            if case .modelUnavailable(let why) = e { return unavailable(why) }
            if case .failed(let detail) = e { NSLog("VOICE_PARSE_ERROR %@", detail) }
            return fail("I could not understand that", e.message, heard: text, canRetry: true)
        } catch {
            if Task.isCancelled { return }
            NSLog("VOICE_PARSE_ERROR %@", "\(error)")
            return fail("I could not understand that", "Say it again, or enter the trip yourself.", heard: text, canRetry: true)
        }
        if Task.isCancelled { return }
        marks.parsed = CACurrentMediaTime()
        NSLog("VOICE_REQUEST %@", String(decoding: parsed.data, as: UTF8.self))
        await solve(request, heard: text, warning: parsed.missedStop ? "No stop was added: I couldn't tell what to stop for. Tap Edit to add it." : nil)
    }

    /// A request from manual entry or an edit: solved the same way, from now.
    func plan(request: TripRequest, heard: String) async {
        let t = CACurrentMediaTime()
        marks = (t, t, 0); phase = .working(heard)
        var r = request; r.avoid = appAvoid
        await solve(r, heard: heard)
    }

    private var appAvoid: [Avoid] {
        let a = RouteModel.shared.avoid
        return (a.tolls ? [Avoid.tolls] : []) + (a.highways ? [.highways] : []) + (a.ferries ? [.ferries] : [])
    }

    private func solve(_ request: TripRequest, heard: String, warning: String? = nil) async {
        let route = RouteModel.shared
        for _ in 0..<600 where route.isPreparing { try? await Task.sleep(for: .milliseconds(100)) }  // the engine is still loading
        // Right after opening the app the first location may not have arrived.
        for _ in 0..<50 where request.origin == nil && route.origin == nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        if Task.isCancelled { return }
        let region: Engine? = if case .ready = route.engineState { route.regionEngine } else { nil }
        // Without an installed region, trips are routed on graph cells fetched for them.
        guard region != nil || CellDirections.enabled else {
            return fail("The map is not ready", "The road data is not loaded yet. Try again in a moment, or enter the trip yourself.", heard: heard)
        }
        let places = PlacesStore.shared.places
        var saved: [String: SavedPlace] = [:]
        if let h = places.home { saved["home"] = SavedPlace(name: h.name, lat: h.lat, lon: h.lon) }
        if let w = places.work { saved["work"] = SavedPlace(name: w.name, lat: w.lat, lon: w.lon) }
        let ctx = SolveContext(now: Date(), timeZone: .current, currentLocation: route.origin.map { EngineCoordinate(lat: $0.latitude, lon: $0.longitude) },
                               savedPlaces: saved, vehicle: route.vehicle.request, profileIsHGV: route.vehicle.hgv)
        solving?.cancel()
        let cancel = CancelToken()
        solving = cancel
        let solved = await PlaceSearch.shared.solve(request, context: ctx, region: region, cancel: cancel)
        if Task.isCancelled { return }
        guard let result = solved else {
            return fail("Search data is missing", "The place index is not installed, so the trip cannot be planned. Install a region under About, Regions.", heard: heard)
        }
        marks.solved = CACurrentMediaTime()
        switch result {
        case .failure(let e): fail("The trip could not be planned", "\(e)", heard: heard)
        case .success(let plan):
            let spokenPlan = PlanSummary.readBack(plan).map { [$0, warning].compactMap { $0 }.joined(separator: " ") }
            let card = Card(heard: heard, request: request, plan: plan, readBack: spokenPlan, warning: warning)
            awaitingShown = card.id
            phase = .card(card)  // CardView.onAppear -> cardShown(_:) closes the clock and speaks the read-back
        }
    }

    /// The card is on screen: the clock stops here (speech end to plan shown), and the engine's one-sentence read-back is spoken.
    func cardShown(_ card: Card) {
        if awaitingShown == card.id {
            awaitingShown = nil
            let now = CACurrentMediaTime()
            latency = Latency(run: run, model: modelName, parse_ms: (marks.parsed - marks.end) * 1000, solve_ms: (marks.solved - marks.parsed) * 1000,
                              render_ms: (now - marks.solved) * 1000)
            if let l = latency {
                print(String(format: "VOICE_LATENCY run=%d model=%@ parse_ms=%.0f solve_ms=%.0f render_ms=%.0f total_ms=%.0f (speech end to plan shown)",
                             l.run, l.model, l.parse_ms, l.solve_ms, l.render_ms, l.total_ms))
                fflush(stdout)
                NSLog("VOICE_LATENCY run=%d model=%@ parse_ms=%.0f solve_ms=%.0f render_ms=%.0f total_ms=%.0f", l.run, l.model, l.parse_ms, l.solve_ms, l.render_ms, l.total_ms)
            }
        }
        guard spoken.insert(card.id).inserted, let s = card.readBack else { return }
        RouteModel.shared.voice.readBack(s)  // the voice mute applies
    }

    // MARK: actions on the card

    func go(_ card: Card) {
        let p = card.plan
        guard let d = p.destination else { return }
        let stops = p.stops.map { Stop(coord: .init(latitude: $0.place.lat, longitude: $0.place.lon), name: $0.place.name) }
        // Leaving now (no spoken departure time): guidance starts as soon as the route is ready; otherwise the route is shown for Start.
        let now = card.request.depart_at == nil && card.request.depart_in_min == nil
        phase = .idle
        Task { await RouteModel.shared.setTrip(destination: .init(latitude: d.lat, longitude: d.lon), name: d.name, stops: stops, startNow: now) }
    }

    /// Edit opens manual entry with this trip filled in. (Voice follow-up edits are not offered: the narrow parser has no
    /// follow-up model, see results/m7/LB-065.md.)
    func edit(_ card: Card) { draft = ManualDraft(request: card.request); showManual = true }

    func enterManually() { draft = ManualDraft(); showManual = true }

    /// One of the engine's options (a TripEdit), applied to the request and solved again.
    func apply(_ option: PlanOption, to card: Card) {
        guard let e = option.edit, let r = try? card.request.apply(e) else { return }
        task?.cancel()
        task = Task { await plan(request: r, heard: card.heard) }
    }

    func submit(_ request: TripRequest) {
        showManual = false
        task?.cancel()
        task = Task { await plan(request: request, heard: "Typed trip") }
    }

    /// `-micCheck N`: opens and closes the microphone N times without the recognizer or the model (the simulator has neither on the
    /// device), every second time over a spoken prompt, and logs the buffers heard or the error.
    private func micCheck(_ runs: Int) async {
        guard await AVAudioApplication.requestRecordPermission() else { return NSLog("MIC_CHECK no permission") }
        for i in 1...runs {
            if i.isMultiple(of: 2) { RouteModel.shared.voice.preview(); try? await Task.sleep(for: .milliseconds(500)) }
            let buffers = OSAllocatedUnfairLock(initialState: 0)
            do {
                let mic = try MicCapture(tap: Self.counter(buffers), lost: {})
                try? await Task.sleep(for: .seconds(1))
                mic.stop()
                NSLog("MIC_CHECK run=%d ok buffers=%d", i, buffers.withLock { $0 })
            } catch { NSLog("MIC_CHECK run=%d error %@", i, error.localizedDescription) }
            try? await Task.sleep(for: .milliseconds(300))
        }
        NSLog("MIC_CHECK done")
    }

    private nonisolated static func counter(_ n: OSAllocatedUnfairLock<Int>) -> AVAudioNodeTapBlock {
        { _, _ in n.withLock { $0 += 1 } }
    }

    // MARK: launch arguments (simulator checks and device measurement)

    /// `-voiceText "<sentence>"`: plan a typed sentence as if it had just been said. `-voiceModelAnswer '<json>'`: use this model
    /// answer ({"destination": {"words": ..}, "stops": [{"words": .., "kind": "category", "category": "fuel"}]}) instead of the
    /// on-device model, which the simulator does not have. `-voiceRuns N`: repeat N times and print the median and worst time
    /// (on an iPhone without `-voiceModelAnswer` this measures the real model). `-voiceDemo listening|manual`: show that state.
    func launchArguments() async {
        let d = UserDefaults.standard
        if d.integer(forKey: "micCheck") > 0 { return await micCheck(d.integer(forKey: "micCheck")) }
        // read from the raw arguments: UserDefaults would parse a value that starts with "{" as a dictionary
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-voiceModelAnswer"), i + 1 < args.count, let j = Optional(args[i + 1]) { scripted = ScriptedTripModel(json: j) }
        switch d.string(forKey: "voiceDemo") {
        case "listening": phase = .listening("take me to the airport and stop for gas"); return
        case "manual": enterManually(); return
        case "unavailable": unavailable("This iPhone does not support Apple Intelligence, which reads the trip you say."); return
        default: break
        }
        guard let text = d.string(forKey: "voiceText"), !text.isEmpty else { return }
        let runs = max(d.integer(forKey: "voiceRuns"), 1)
        var totals: [Double] = []
        for i in 1...runs {
            run = i
            if i > 1 { phase = .idle; try? await Task.sleep(for: .milliseconds(400)) }
            await plan(text: text)
            for _ in 0..<50 where awaitingShown != nil { try? await Task.sleep(for: .milliseconds(100)) }
            if let l = latency, l.run == i { totals.append(l.total_ms) }
        }
        if runs > 1, !totals.isEmpty {
            let s = totals.sorted()
            print(String(format: "VOICE_LATENCY_SUMMARY runs=%d model=%@ median_ms=%.0f worst_ms=%.0f", totals.count, modelName, s[s.count / 2], s.last!))
            fflush(stdout)
            NSLog("VOICE_LATENCY_SUMMARY runs=%d model=%@ median_ms=%.0f worst_ms=%.0f", totals.count, modelName, s[s.count / 2], s.last!)
        }
    }
}
