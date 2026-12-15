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

    static let categories = "fuel, ev_charging, coffee, pharmacy, restaurant, fast_food, pizza, bakery, ice_cream, grocery, convenience, restroom, bank, hospital, car_wash, atm, parking, hotel"

    static func instructions(edit: Bool, now: String) -> String {
        let common = """
        You turn one spoken sentence from a driver into structured trip data. You never pick real places, \
        order stops, compute times or judge feasibility. Current local date and time: \(now).
        Rules:
        - Copy place names exactly as heard into query. Never correct or complete a name. Drop fillers (um, uh, \
        okay, please) and a leading "a", "the" or "my". Keep qualifiers like "in Cary". "home" and "work" stay as spoken.
        - kind: brand for a chain (Starbucks, Walgreens, Sheetz), category for a generic kind of place (the \
        query is then one category id: \(categories)), place for a named venue or town. "gas", "fill up" mean fuel; \
        "somewhere to eat", "dinner" mean restaurant; "bathroom" means restroom; "emergency room" means hospital. \
        A kind of place not in the list is a place with the spoken words.
        - Times are 24-hour "HH:MM": 8 PM is "20:00", noon "12:00". With no am/pm pick the likelier one. \
        "in ten minutes" is a relative minutes field, not a clock time. Use at most one of arrive_by and arrive_in_min, and one of depart_at and depart_in_min.
        - Distances stay in miles, heights and lengths in feet, weights in pounds. Do not convert units.
        - before is destination only when the driver explicitly says the stop comes before the destination or event. \
        where is near_destination only for a stop near the destination ("a pharmacy near the stadium").
        - order is given only if the driver says to visit stops in a spoken order (first, then). Otherwise best.
        - avoid lists only things the driver wants avoided; "back roads" and "no interstates" mean highways; \
        "tolls are fine" lists nothing. At most 4 stops.
        - If the driver corrects themselves, use the final version. Leave a field null or empty when it was not said.
        """
        if !edit { return common + "\nOutput a complete trip request." }
        return common + """

        The driver already has a trip and is changing it. Output only what changes. Leave every field the driver \
        did not touch null or empty. remove_stops holds 0-based indexes into the previous stops. A stop replaced \
        is a remove plus an add. To forget a field, put its name in clear.
        """
    }

    static func prompt(for c: SpikeCase) -> String {
        guard let ctx = c.context else { return c.text }
        let data = try? JSONSerialization.data(withJSONObject: ctx, options: [.sortedKeys])
        let json = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        var lines = "Previous request: \(json)\nStops by index:"
        let stops = (ctx["stops"] as? [[String: Any]]) ?? []
        if stops.isEmpty { lines += " (none)" }
        for (i, s) in stops.enumerated() {
            lines += "\n\(i): \(s["query"] as? String ?? "") (\(s["kind"] as? String ?? ""))"
        }
        return lines + "\nDriver says: \(c.text)"
    }

    // MARK: run

    static func loadCases() -> [SpikeCase] {
        guard let url = Bundle.main.url(forResource: "requests", withExtension: "jsonl"),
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
        defer { running = false }
        let model = SystemLanguageModel.default
        availability = Self.describe(model.availability)
        let cases = Self.loadCases()
        total = cases.count
        let device = UIDevice.current
        var info: [String: Any] = [
            "availability": availability, "os": device.systemVersion, "cases": cases.count,
            "model_identifier": Self.machine(),
        ]
        // Building the schemas fails loudly here if a type is not expressible as guided generation.
        info["schema_request"] = String(describing: GTripRequest.generationSchema).count > 0
        info["schema_edit"] = String(describing: GTripEdit.generationSchema).count > 0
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
            let isEdit = c.context != nil
            let session = LanguageModelSession(model: model, instructions: Self.instructions(edit: isEdit, now: now))
            let opts = GenerationOptions(samplingMode: .greedy)
            var output: Any = NSNull()
            var note = ""
            let t0 = clock.now
            do {
                if isEdit {
                    let r = try await session.respond(to: Self.prompt(for: c), generating: GTripEdit.self, options: opts)
                    output = JSONOut.edit(r.content)
                } else {
                    let r = try await session.respond(to: Self.prompt(for: c), generating: GTripRequest.self, options: opts)
                    output = JSONOut.request(r.content)
                }
            } catch {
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
        summary = "\(cases.count) cases, \(failures) generation failures. Median \(Int(median)) ms, worst \(Int(sorted.last ?? 0)) ms. Score lb061-outputs.jsonl with scripts/voice/score.py."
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
