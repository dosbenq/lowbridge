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
    static var summaryURL: URL { documents.appendingPathComponent("lb061-summary.json") }

    // MARK: prompts

    static func role(now: String) -> String {
        "You read what a driver said to a car and answer one question about it, copying words exactly as heard. Do not guess or invent anything the driver did not say. Current local date and time: \(now)."
    }

    static let rules = """
    Rules: copy place names exactly as heard (never correct them); drop filler words (um, uh, okay, please) and a leading a, the or my. "home" and "work" are specific places. A chain is a chainBrand (Starbucks, Walgreens, Target, Sheetz, Chick-fil-A). A generic kind of place (gas station, pharmacy, coffee shop, somewhere to eat, bathroom, hospital, bank, ATM, parking, hotel, ice cream place) is a kindOfPlace. Anything else is a specificPlace.
    """

    static func textInstructions(now: String) -> String { """
    You convert what a driver says into a JSON trip request. Output one JSON object and nothing else. Current local date and time: \(now).
    Fields (leave out any field the driver did not mention): destination {query, kind}, origin {query, kind}, stops [{kind, query, where, before, within_mi}], arrive_by "HH:MM" 24-hour, arrive_in_min, depart_at "HH:MM", depart_in_min, day "tomorrow" (omit for today), fuel_range_mi, order "given" only if the stops must be in spoken order, avoid ["tolls","highways","ferries"], vehicle {type, height_ft, length_ft, weight_lb}.
    kind is "place" (named place or town), "brand" (a chain) or "category" (generic kind of place; query must be one of: fuel, ev_charging, coffee, pharmacy, restaurant, fast_food, pizza, bakery, ice_cream, grocery, convenience, restroom, bank, hospital, car_wash, atm, parking, hotel). where is "on_the_way" or "near_destination". before is "destination" only if the stop must come before the destination. Copy names as heard; drop filler words.
    For a change to an existing trip output only the changed fields: destination, add_stops, remove_stops (0-based numbers), arrive_by, depart_at, fuel_range_mi, add_avoid, remove_avoid, clear (names of fields to forget).
    Examples:
    Driver: um take me to Lake Wheeler
    JSON: {"destination":{"query":"Lake Wheeler","kind":"place"}}
    Driver: head to Garner and uh grab a Taco Bell first, then find gas, and be there by 6:15 tonight
    JSON: {"destination":{"query":"Garner","kind":"place"},"stops":[{"kind":"brand","query":"Taco Bell","where":"on_the_way","before":"destination"},{"kind":"category","query":"fuel","where":"on_the_way"}],"arrive_by":"18:15"}
    Driver: from Cary to the airport, no tolls, I've got 50 miles of range
    JSON: {"destination":{"query":"the airport","kind":"place"},"origin":{"query":"Cary","kind":"place"},"avoid":["tolls"],"fuel_range_mi":50}
    Previous stops 0: Dunkin'. Driver: skip the Dunkin' and add a bank
    EDIT JSON: {"remove_stops":[0],"add_stops":[{"kind":"category","query":"bank","where":"on_the_way"}]}
    """ }

    static func fullQuestion(_ text: String) -> String {
        """
        Driver said: "\(text)"

        Fill in: the destination (where the trip ends); the starting point only if stated; the stops to make on the way (not the destination); whether the stops must be in spoken order; the arrival deadline only if stated ("by 7:30", "in ten minutes"); the departure time only if stated ("leave at 5"); whether it says tomorrow; roads to avoid only if asked; remaining driving range only if stated; the vehicle only if described. Use isMentioned false and empty lists for anything not said.
        \(rules)
        Clock times are hour 1 to 12 with isPM; with no AM or PM pick the likelier one (a movie or dinner at 8 is PM, "in the morning" is AM).
        """
    }

    static func editQuestion(_ c: SpikeCase, withTask: Bool = true) -> String {
        guard let ctx = c.context else { return c.text }
        var lines = "The driver already has a trip to \((ctx["destination"] as? [String: Any])?["query"] as? String ?? "?"). Previous stops:"
        let stops = (ctx["stops"] as? [[String: Any]]) ?? []
        if stops.isEmpty { lines += " (none)" }
        for (i, s) in stops.enumerated() { lines += "\n\(i): \(s["query"] as? String ?? "")" }
        if let a = ctx["arrive_by"] as? String { lines += "\nCurrent arrive-by time: \(a)" }
        if let a = ctx["avoid"] as? [String], !a.isEmpty { lines += "\nCurrently avoiding: \(a.joined(separator: ", "))" }
        if !withTask { return lines + "\nNow the driver says: \"\(c.text)\"" }
        return lines + """

        Now the driver says: "\(c.text)"

        Fill in only what this sentence changes: a new destination; the numbers of previous stops to remove; new stops to add (a swap is a remove plus an add); a new or removed arrival time; a new or removed departure time; roads to avoid or no longer avoid; a new remaining range. Everything the sentence does not mention stays false, empty or not mentioned.
        \(rules)
        Clock times are hour 1 to 12 with isPM.
        """
    }

    /// One case mapped to trip_request.md JSON. "flat": one call. "atomic": one small call per question.
    func parse(_ c: SpikeCase, strategy: String, now: String) async throws -> [String: Any] {
        let opts = GenerationOptions(samplingMode: .greedy)
        func ask<T: Generable>(_ type: T.Type, _ question: String) async throws -> T {
            let s = LanguageModelSession(model: SystemLanguageModel.default, instructions: Self.role(now: now))
            return try await s.respond(to: question, generating: type, options: opts).content
        }
        if strategy == "text" {
            // Diagnostic: no guided generation. Few-shot prompt, the model writes the JSON as text, Swift parses it.
            let s = LanguageModelSession(model: SystemLanguageModel.default, instructions: Self.textInstructions(now: now))
            let prompt = c.context == nil ? "Driver: \(c.text)\nJSON:" : Self.editQuestion(c, withTask: false) + "\nEDIT JSON:"
            let raw = try await s.respond(to: prompt, options: opts).content
            var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let a = t.firstIndex(of: "{"), let b = t.lastIndex(of: "}"), a < b { t = String(t[a...b]) }
            guard let o = try JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] else {
                throw NSError(domain: "LB061", code: 1, userInfo: [NSLocalizedDescriptionKey: "not a JSON object: \(raw.prefix(80))"])
            }
            return o
        }
        func yn(_ q: String, _ question: String) async throws -> Bool {
            try await ask(GYesNo.self, q + "\n" + question + " Answer yes or no.").answer == .yes
        }
        if strategy == "gated" {
            if let ctx = c.context {
                let q = Self.editQuestion(c, withTask: false)
                let timeRules = "Clock times are hour 1 to 12 with isPM."
                var dest = GDestinationEdit(changesDestination: false, destination: GDestination(name: "", kind: .specificPlace, category: .fuel))
                if try await yn(q, "Does the driver give a NEW destination?") {
                    dest = GDestinationEdit(changesDestination: true, destination: try await ask(GDestination.self, q + "\nAnswer only: what is the new destination?\n" + Self.rules))
                }
                var removed: [Int] = []
                if try await yn(q, "Does the driver remove one or more of the previous stops?") {
                    removed = try await ask(GRemoveStops.self, q + "\nAnswer only: which previous stops (by number) does the driver remove?").removedStopNumbers
                }
                var added = GStops(stops: [])
                if try await yn(q, "Does the driver add a NEW stop?") {
                    added = try await ask(GStops.self, q + "\nAnswer only: which new stops does the driver add?\n" + Self.rules)
                }
                func timeEdit(_ label: String) async throws -> GTimeEdit {
                    var t = GTimeEdit(setsNewTime: false, removesTime: false, time: GTime(isMentioned: false, kind: .clockTime, hour: 12, minute: 0, isPM: true, minutes: 1))
                    if try await yn(q, "Does the driver set a new \(label) time?") {
                        t.setsNewTime = true
                        t.time = try await ask(GTime.self, q + "\nAnswer only about the new \(label) time. isMentioned true. " + timeRules)
                    } else if try await yn(q, "Does the driver drop the \(label) time (forget it, doesn't matter)?") { t.removesTime = true }
                    return t
                }
                let arrive = try await timeEdit("ARRIVAL")
                let depart = try await timeEdit("DEPARTURE")
                var av = GAvoidEdit(addsTolls: false, addsHighways: false, addsFerries: false, removesTolls: false, removesHighways: false, removesFerries: false)
                av.addsTolls = try await yn(q, "Does the driver ask to avoid tolls?")
                av.addsHighways = try await yn(q, "Does the driver ask to avoid highways or interstates (or take back roads)?")
                av.addsFerries = try await yn(q, "Does the driver ask to avoid ferries?")
                av.removesTolls = try await yn(q, "Does the driver say tolls are fine now or no longer need to be avoided?")
                av.removesHighways = try await yn(q, "Does the driver say highways are fine now or no longer need to be avoided?")
                av.removesFerries = try await yn(q, "Does the driver say ferries are fine now or no longer need to be avoided?")
                var range = GRangeEdit(setsNewRange: false, miles: 1)
                if try await yn(q, "Does the driver state a new remaining driving range in miles?") {
                    range = GRangeEdit(setsNewRange: true, miles: try await ask(GMilesAnswer.self, q + "\nAnswer only: how many miles of range?").miles)
                }
                return JSONOut.edit(GFlatEdit(destination: dest, removed: GRemoveStops(removedStopNumbers: removed), added: added, arrive: arrive, depart: depart, avoid: av, range: range), context: ctx)
            }
            let q = "Driver said: \"\(c.text)\""
            let dest = try await ask(GDestination.self, q + "\nAnswer only: where is the driver going (the destination)?\n" + Self.rules)
            var start = GStart(mentionsStartingPoint: false, name: "")
            if try await yn(q, "Does the driver name a place to START the trip from?") {
                start = GStart(mentionsStartingPoint: true, name: try await ask(GName.self, q + "\nAnswer only: what place does the trip start from?").name)
            }
            var stops = GStops(stops: [])
            if try await yn(q, "Besides the destination, does the driver want to stop at any other place on the way?") {
                stops = try await ask(GStops.self, q + "\nAnswer only: which places does the driver want to stop at on the way (not the destination)?\n" + Self.rules)
            }
            var order = GOrder(inSpokenOrder: false)
            if stops.stops.count > 1, try await yn(q, "Does the driver say the stops must be visited in the order spoken (first, then, in that order)?") { order = GOrder(inSpokenOrder: true) }
            let timeRules = "Clock times are hour 1 to 12 with isPM; with no AM or PM pick the likelier one (a movie or dinner at 8 is PM, \"in the morning\" is AM)."
            let none = GTime(isMentioned: false, kind: .clockTime, hour: 12, minute: 0, isPM: true, minutes: 1)
            var arrive = none, depart = none
            if try await yn(q, "Does the driver state a deadline for ARRIVING (be there by, arrive by, in N minutes)?") {
                arrive = try await ask(GTime.self, q + "\nAnswer only about the ARRIVAL deadline. isMentioned true. " + timeRules)
            }
            if try await yn(q, "Does the driver state when to LEAVE (leave at, leave in N minutes)?") {
                depart = try await ask(GTime.self, q + "\nAnswer only about the DEPARTURE time. isMentioned true. " + timeRules)
            }
            let day = GDay(saysTomorrow: try await yn(q, "Does the driver say tomorrow?"))
            let avoid = GAvoid(
                avoidsTolls: try await yn(q, "Does the driver ask to avoid tolls (not \"tolls are fine\")?"),
                avoidsHighways: try await yn(q, "Does the driver ask to avoid highways or interstates, or to take back roads?"),
                avoidsFerries: try await yn(q, "Does the driver ask to avoid ferries?"))
            var range = GRange(isMentioned: false, miles: 1)
            if try await yn(q, "Does the driver say how many miles of driving range or fuel they have left?") {
                range = GRange(isMentioned: true, miles: try await ask(GMilesAnswer.self, q + "\nAnswer only: how many miles of range does the driver say they have left?").miles)
            }
            var vehicle = GVehicle(isMentioned: false, type: .unspecified, heightFt: 0, lengthFt: 0, weightLb: 0)
            if try await yn(q, "Does the driver describe their own vehicle (type, height, length or weight)?") {
                vehicle = try await ask(GVehicle.self, q + "\nAnswer only about the driver's vehicle. isMentioned true. Heights and lengths in feet (12 foot 6 is 12.5), weight in pounds, 0 if not said.")
            }
            return JSONOut.request(GFlatRequest(destination: dest, start: start, stops: stops, order: order, arrive: arrive, depart: depart, day: day, avoid: avoid, range: range, vehicle: vehicle))
        }
        // "atomic": one small call per question, no yes/no gate.
        if let ctx = c.context {
            if strategy == "flat" {
                return JSONOut.edit(try await ask(GFlatEdit.self, Self.editQuestion(c)), context: ctx)
            }
            let q = Self.editQuestion(c)
            let e = GFlatEdit(
                destination: try await ask(GDestinationEdit.self, q + "\nAnswer only: does the driver give a new destination?"),
                removed: try await ask(GRemoveStops.self, q + "\nAnswer only: which previous stops does the driver remove?"),
                added: try await ask(GStops.self, q + "\nAnswer only: which new stops does the driver add?"),
                arrive: try await ask(GTimeEdit.self, q + "\nAnswer only about the ARRIVAL deadline."),
                depart: try await ask(GTimeEdit.self, q + "\nAnswer only about the DEPARTURE time."),
                avoid: try await ask(GAvoidEdit.self, q + "\nAnswer only about roads to avoid or stop avoiding."),
                range: try await ask(GRangeEdit.self, q + "\nAnswer only about remaining driving range."))
            return JSONOut.edit(e, context: ctx)
        }
        if strategy == "flat" { return JSONOut.request(try await ask(GFlatRequest.self, Self.fullQuestion(c.text))) }
        let q = "Driver said: \"\(c.text)\"\n\(Self.rules)\nClock times are hour 1 to 12 with isPM; with no AM or PM pick the likelier one (a movie or dinner at 8 is PM, \"in the morning\" is AM)."
        let dest = try await ask(GDestination.self, q + "\nAnswer only: where is the driver going (the destination)?")
        let start = try await ask(GStart.self, q + "\nAnswer only: does the driver say where to start from?")
        let stops = try await ask(GStops.self, q + "\nAnswer only: which places does the driver want to stop at on the way (not the destination)? Empty if none.")
        let order = stops.stops.count > 1 ? try await ask(GOrder.self, q + "\nAnswer only: must the stops be visited in the spoken order?") : GOrder(inSpokenOrder: false)
        let arrive = try await ask(GTime.self, q + "\nAnswer only about an ARRIVAL deadline (be there by, arrive by, in N minutes). isMentioned false if none.")
        let depart = try await ask(GTime.self, q + "\nAnswer only about a DEPARTURE time (leave at, leave in N minutes). isMentioned false if none.")
        let day = try await ask(GDay.self, q + "\nAnswer only: does the driver say tomorrow?")
        let avoid = try await ask(GAvoid.self, q + "\nAnswer only: which roads does the driver ask to avoid? (\"back roads\", \"no interstates\" mean highways; \"tolls are fine\" means none.)")
        let range = try await ask(GRange.self, q + "\nAnswer only: does the driver state how many miles of driving range or fuel they have left?")
        let vehicle = try await ask(GVehicle.self, q + "\nAnswer only: does the driver describe their vehicle (car, van, truck, RV, its height, length or weight)?")
        return JSONOut.request(GFlatRequest(destination: dest, start: start, stops: stops, order: order, arrive: arrive, depart: depart, day: day, avoid: avoid, range: range, vehicle: vehicle))
    }

    // MARK: run

    static func loadCases(set: String) -> [SpikeCase] {
        guard let url = Bundle.main.url(forResource: ["dev": "dev_requests", "fresh": "fresh_requests"][set] ?? "requests", withExtension: "jsonl"),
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

    static func outputsURL(_ strategy: String) -> URL { documents.appendingPathComponent("lb061-outputs-\(strategy).jsonl") }

    func run() async {
        guard !running else { return }
        running = true; results = []; summary = ""
        try? FileManager.default.removeItem(at: Self.summaryURL)  // so a poller never reads the previous run's summary
        defer { running = false }
        let model = SystemLanguageModel.default
        availability = Self.describe(model.availability)
        let setName = UserDefaults.standard.string(forKey: "set") ?? "gate"
        let strategies = (UserDefaults.standard.string(forKey: "strategy") ?? "atomic").split(separator: ",").map(String.init)
        let cases = Self.loadCases(set: setName)
        total = strategies.reduce(0) { $0 + ($1.hasPrefix("narrow") ? cases.filter { $0.context == nil }.count : cases.count) }
        var info: [String: Any] = [
            "availability": availability, "os": UIDevice.current.systemVersion, "cases": cases.count,
            "model_identifier": Self.machine(), "set": setName, "strategies": strategies,
        ]
        guard case .available = model.availability else {
            status = "Model unavailable"
            info["error"] = availability
            Self.write(info, to: Self.summaryURL)
            print("LB061 UNAVAILABLE \(availability)")
            return
        }
        let f = DateFormatter(); f.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        let now = f.string(from: Date())
        let clock = ContinuousClock()
        var stats: [String: Any] = [:]
        for strategy in strategies {
            let narrow = strategy.hasPrefix("narrow")
            func open(_ url: URL) -> FileHandle? {
                try? FileManager.default.removeItem(at: url)
                FileManager.default.createFile(atPath: url.path, contents: nil)
                return try? FileHandle(forWritingTo: url)
            }
            let handle = open(Self.outputsURL(strategy))
            let rawHandle = narrow ? open(Self.outputsURL(strategy + "-raw")) : nil
            // LB-080: the narrow scope has no spoken follow-ups, so edit cases are not run (see results/m7/LB-080.md)
            let todo = narrow ? cases.filter { $0.context == nil } : cases
            var latencies: [Double] = []
            var failures = 0
            for (i, c) in todo.enumerated() {
                status = "\(strategy): \(i + 1) of \(todo.count) (\(c.id))"
                var output: Any = NSNull()
                var raw: Any = NSNull()
                var note = ""
                let t0 = clock.now
                do {
                    if narrow { (output, raw) = try await parseNarrow(c, strategy: strategy) } else { output = try await parse(c, strategy: strategy, now: now) }
                } catch {
                    note = String(describing: error)
                    failures += 1
                }
                let d = clock.now - t0
                let ms = Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
                latencies.append(ms)
                func write(_ h: FileHandle?, _ out: Any, _ tag: String) {
                    var row: [String: Any] = ["id": c.id, "output": out, "latency_ms": (ms * 10).rounded() / 10]
                    if !note.isEmpty { row["error"] = note }
                    if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) {
                        h?.write(data); h?.write(Data("\n".utf8))
                        print("LB061 \(tag) " + String(decoding: data, as: UTF8.self))
                    }
                }
                write(handle, output, strategy)
                if narrow { write(rawHandle, raw, strategy + "-raw") }
                results.append(CaseResult(id: "\(strategy) \(c.id)", text: c.text, ok: note.isEmpty, latencyMs: ms, note: note))
            }
            try? handle?.close()
            try? rawHandle?.close()
            let sorted = latencies.sorted()
            let n = sorted.count
            let median = n == 0 ? 0 : (n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2)
            stats[strategy] = ["generation_failures": failures, "latency_median_ms": median.rounded(), "latency_worst_ms": (sorted.last ?? 0).rounded(),
                               "latency_first_case_ms": (latencies.first ?? 0).rounded(), "latency_worst_after_first_ms": (latencies.dropFirst().max() ?? 0).rounded()]
        }
        info["stats"] = stats
        info["finished"] = true
        Self.write(info, to: Self.summaryURL)
        status = "Done"
        summary = "\(cases.count) cases (\(setName)) x \(strategies.joined(separator: ", ")). Results in Documents/lb061-outputs-<strategy>.jsonl."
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
