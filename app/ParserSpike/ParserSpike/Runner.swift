import Foundation
import FoundationModels
import SwiftUI
import UIKit

struct SpikeCase {
    let id: String
    let text: String
    let context: [String: Any]?
}

struct CaseResult: Identifiable {
    let id: String
    let text: String
    let ok: Bool
    let latencyMs: Double
    let note: String
}

@MainActor
final class SpikeRunner: ObservableObject {
    @Published var status = "Idle"
    @Published var availability = "not checked"
    @Published var results: [CaseResult] = []
    @Published var total = 0
    @Published var summary = ""
    @Published var running = false

    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static var outputsURL: URL { documents.appendingPathComponent("lb061-outputs.jsonl") }
    static var summaryURL: URL { documents.appendingPathComponent("lb061-summary.json") }

    // MARK: prompts

    static func routeInstructions(now: String) -> String { """
    You read a driver's spoken sentence and extract the route. Current local date and time: \(now).
    - destination: where the trip ends. Copy the name exactly as heard (never correct it). Drop filler words (um, uh, okay, please) and a leading "a", "the" or "my". Keep qualifiers such as "in Cary". "home" and "work" are named places.
    - Use brand for a chain (Starbucks, Walgreens, Target, Sheetz). Use category only for a generic kind of place (gas station, pharmacy, coffee shop, somewhere to eat, bathroom, hospital, bank, ATM, parking, hotel). Use named for a specific place, venue, or town.
    - stops: extra places to visit on the way, in spoken order. The destination is never also a stop. No stops: empty list.
    - startsFrom is currentLocation unless the driver names a starting point ("from X", "leaving X").
    - nearDestination only for a stop "near there" or "near the stadium". beforeDestination only if the driver says the stop is before the destination or event. visitInSpokenOrder only for "first ... then ..." or "in that order".
    Example: "uh get me to the Lakeside Diner, and I need a pharmacy on the way" -> destination named Lakeside Diner, one stop category pharmacy.
    """ }

    static func timeInstructions(now: String) -> String { """
    You read a driver's spoken sentence and extract only its times. Current local date and time: \(now).
    - arrive: a deadline at the destination ("be there by 7:30", "get me there in ten minutes"). "by" a clock time is clock, "in N minutes" is inMinutes.
    - depart: when to leave ("leave at 5", "leave in 20 minutes"). If the driver does not say when to leave, depart is notSaid.
    - Use notSaid for anything the sentence does not state. Do not invent times.
    - Clock times are hour 1-12, minute, isPM. With no AM or PM pick the likelier one (a movie or dinner at 8 is PM; "in the morning" is AM). If the driver corrects themselves, use the last time.
    - tomorrow only if the driver says tomorrow.
    Example: "be at the airport by 6 tomorrow morning" -> arrive clock 6:00 AM, depart notSaid, tomorrow true.
    """ }

    static let optionsInstructions = """
    You read a driver's spoken sentence and extract only road options, fuel range and vehicle.
    - avoidTolls, avoidHighways, avoidFerries: true only when the driver asks to avoid them ("back roads" and "no interstates" mean avoidHighways). "Tolls are fine" means false. All false when nothing is said.
    - rangeMiles: the driver's remaining driving range in miles ("40 miles of range", "25 miles left in the tank"); 0 if not said. Do not use trip distances.
    - vehicle: only if the driver describes their vehicle (type car, van, truck or rv, and size). Heights and lengths in feet as spoken (12 foot 6 is 12.5), weight in pounds. Everything 0 and type none when no vehicle is described.
    """

    static func editInstructions(now: String) -> String { """
    The driver already has a trip and is changing it. Output only what the driver changes; use unchanged, an empty list or false for everything else. Current local date and time: \(now).
    - removeStops: 0-based numbers from the list of previous stops. Replacing a stop is a remove plus an add.
    - Copy new place names as heard. brand for a chain, category for a generic kind of place, named for a specific place.
    - arrive is the deadline; remove it when the driver says to forget the time. Clock times are hour 1-12, minute, isPM.
    - addAvoid / removeAvoid for tolls, highways, ferries ("tolls are fine now" removes tolls).
    Example: previous stops 0 Starbucks, 1 fuel; "drop the Starbucks" -> removeStops [0], nothing else.
    """ }

    static func prompt(for c: SpikeCase) -> String {
        guard let ctx = c.context else { return c.text }
        let data = try? JSONSerialization.data(withJSONObject: ctx, options: [.sortedKeys])
        let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        var lines = "Previous request: \(json)\nPrevious stops:"
        let stops = (ctx["stops"] as? [[String: Any]]) ?? []
        if stops.isEmpty { lines += " (none)" }
        for (i, s) in stops.enumerated() {
            lines += "\n\(i): \(s["query"] as? String ?? "") (\(s["kind"] as? String ?? ""))"
        }
        return lines + "\nDriver says: \(c.text)"
    }

    /// One case, one or three or four model calls, mapped to trip_request.md JSON.
    func parse(_ c: SpikeCase, strategy: String, now: String) async throws -> [String: Any] {
        let model = SystemLanguageModel.default
        let opts = GenerationOptions(samplingMode: .greedy)
        func session(_ instructions: String) -> LanguageModelSession {
            LanguageModelSession(model: model, instructions: instructions)
        }
        if let ctx = c.context {
            let r = try await session(Self.editInstructions(now: now))
                .respond(to: Self.prompt(for: c), generating: GEditPass.self, options: opts)
            return JSONOut.edit(r.content, context: ctx)
        }
        if strategy == "oneshot" {
            let ins = Self.routeInstructions(now: now) + "\n" + Self.timeInstructions(now: now) + "\n" + Self.optionsInstructions
            let r = try await session(ins).respond(to: c.text, generating: GOneShot.self, options: opts)
            return JSONOut.request(route: r.content.route, times: r.content.times, options: r.content.options)
        }
        let route = try await session(Self.routeInstructions(now: now)).respond(to: c.text, generating: GRoutePass.self, options: opts)
        let times = try await session(Self.timeInstructions(now: now)).respond(to: c.text, generating: GTimePass.self, options: opts)
        let optsR = try await session(Self.optionsInstructions).respond(to: c.text, generating: GOptionsPass.self, options: opts)
        return JSONOut.request(route: route.content, times: times.content, options: optsR.content)
    }

    // MARK: run

    static func loadCases(set: String) -> [SpikeCase] {
        guard let url = Bundle.main.url(forResource: set == "dev" ? "dev_requests" : "requests", withExtension: "jsonl"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = o["id"] as? String, let t = o["text"] as? String else { return nil }
            return SpikeCase(id: id, text: t, context: o["context"] as? [String: Any])
        }
    }

    static func describe(_ a: SystemLanguageModel.Availability) -> String {
        switch a {
        case .available: return "available"
        case .unavailable(let r):
            switch r {
            case .deviceNotEligible: return "unavailable: device not eligible"
            case .appleIntelligenceNotEnabled: return "unavailable: Apple Intelligence not enabled"
            case .modelNotReady: return "unavailable: model not ready (still downloading?)"
            @unknown default: return "unavailable: \(r)"
            }
        @unknown default: return "unavailable: unknown"
        }
    }

    func run() async {
        guard !running else { return }
        running = true; results = []; summary = ""
        try? FileManager.default.removeItem(at: Self.summaryURL)  // so a poller never reads the previous run's summary
        defer { running = false }
        let model = SystemLanguageModel.default
        availability = Self.describe(model.availability)
        let setName = UserDefaults.standard.string(forKey: "set") ?? "gate"
        let strategy = UserDefaults.standard.string(forKey: "strategy") ?? "multipass"
        let cases = Self.loadCases(set: setName)
        total = cases.count
        let device = UIDevice.current
        var info: [String: Any] = [
            "availability": availability, "os": device.systemVersion, "cases": cases.count,
            "model_identifier": Self.machine(), "set": setName, "strategy": strategy,
        ]
        guard case .available = model.availability else {
            status = "Model unavailable"
            info["error"] = availability
            Self.write(info, to: Self.summaryURL)
            print("LB061 UNAVAILABLE \(availability)")
            return
        }
        try? FileManager.default.removeItem(at: Self.outputsURL)
        FileManager.default.createFile(atPath: Self.outputsURL.path, contents: nil)
        let handle = try? FileHandle(forWritingTo: Self.outputsURL)
        let f = DateFormatter(); f.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        let now = f.string(from: Date())
        var latencies: [Double] = []
        var failures = 0
        let clock = ContinuousClock()
        for (i, c) in cases.enumerated() {
            status = "Running \(i + 1) of \(cases.count): \(c.id)"
            var output: Any = NSNull()
            var note = ""
            let t0 = clock.now
            do { output = try await parse(c, strategy: strategy, now: now) } catch {
                note = String(describing: error)
                failures += 1
            }
            let d = clock.now - t0
            let ms = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
            latencies.append(ms)
            var row: [String: Any] = ["id": c.id, "output": output, "latency_ms": (ms * 10).rounded() / 10]
            if !note.isEmpty { row["error"] = note }
            if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) {
                handle?.write(data); handle?.write(Data("\n".utf8))
                print("LB061 " + String(decoding: data, as: UTF8.self))
            }
            results.append(CaseResult(id: c.id, text: c.text, ok: note.isEmpty, latencyMs: ms, note: note))
        }
        try? handle?.close()
        let sorted = latencies.sorted()
        let median = sorted.isEmpty ? 0 : (sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2)
        info["generation_failures"] = failures
        info["latency_median_ms"] = median.rounded()
        info["latency_worst_ms"] = (sorted.last ?? 0).rounded()
        info["finished"] = true
        Self.write(info, to: Self.summaryURL)
        status = "Done"
        summary = "\(cases.count) cases (\(setName), \(strategy)), \(failures) generation failures. Median \(Int(median)) ms, worst \(Int(sorted.last ?? 0)) ms."
        print("LB061 DONE \(summary)")
    }

    static func write(_ obj: [String: Any], to url: URL) {
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .prettyPrinted]) { try? d.write(to: url) }
    }

    static func machine() -> String {
        var s = utsname(); uname(&s)
        let id = withUnsafePointer(to: &s.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? id
    }
}
