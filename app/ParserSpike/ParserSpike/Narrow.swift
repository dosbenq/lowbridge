import Foundation
import FoundationModels

// LB-080: the narrow scope (issue 115, 2026-12-15). Speech gives the destination and up to 4 stops; times only when
// said explicitly, by rules (Rules/TimeRules.swift); avoid, vehicle, day, order, origin and range come from the app's
// settings UI and are not asked. Guides and instructions name no place, brand or example word (LB-061 saw schema
// examples leak into outputs), only the category enum ids, which the output needs.

@Generable enum NKind: String {
    case specificPlace
    case brandOrChain
    case typeOfPlace
}

@Generable enum NLocation: String {
    case alongTheRoute
    case nearTheDestination
}

@Generable struct NPlace {
    @Guide(description: "The driver's own words for this place, copied from the sentence.")
    var words: String
    var kind: NKind
    @Guide(description: "Used only when kind is typeOfPlace: the category that matches the driver's words.")
    var category: GCategory
}

@Generable struct NStop {
    @Guide(description: "The driver's own words for this stop, copied from the sentence.")
    var words: String
    var kind: NKind
    @Guide(description: "Used only when kind is typeOfPlace: the category that matches the driver's words.")
    var category: GCategory
    @Guide(description: "nearTheDestination only if the driver says the stop is near or around the destination; otherwise alongTheRoute.")
    var location: NLocation
}

@Generable struct NTrip {
    @Guide(description: "The place where the trip ends.")
    var destination: NPlace
    @Guide(description: "Other places the driver explicitly asks to stop at. Empty when the driver asks for no stop.", .maximumCount(4))
    var stops: [NStop]
}

@Generable struct NStops {
    @Guide(description: "Places other than the destination that the driver explicitly asks to stop at. Empty when the driver asks for no stop.", .maximumCount(4))
    var stops: [NStop]
}

extension SpikeRunner {
    static let narrowInstructions = """
    You read one sentence that a driver said to a car's navigation app and fill in a short form. Copy the driver's words exactly; never correct, translate or add words. Fill in only what the sentence says.
    The destination is the place where the trip ends.
    A stop is a different place that the driver explicitly asks to visit on the way or near the destination. Many sentences ask for no stop, and then the list of stops is empty. The destination is never a stop. Never add a stop the driver did not ask for.
    kind: specificPlace for a named place, town, street, building, park or venue; brandOrChain for the name of a business with many branches; typeOfPlace for a generic kind of business or service that has no name.
    """

    static func modelPlace(_ p: NPlace) -> ModelPlace { ModelPlace(words: p.words, kind: kind(p.kind), category: p.category.rawValue) }
    static func kind(_ k: NKind) -> PlaceKind { k == .specificPlace ? .place : (k == .brandOrChain ? .brand : .category) }
    static func modelStop(_ s: NStop) -> ModelStop {
        ModelStop(ModelPlace(words: s.words, kind: kind(s.kind), category: s.category.rawValue),
                  where_: s.location == .nearTheDestination ? .nearDestination : .onTheWay)
    }

    /// (output with the rules, raw output: the model's answer plus the time rules, no stop rules).
    /// "narrow": one call for destination and stops. "narrowsplit": a destination call, then a stops call that is told the destination.
    func parseNarrow(_ c: SpikeCase, strategy: String) async throws -> (rules: [String: Any], raw: [String: Any]) {
        let opts = GenerationOptions(samplingMode: .greedy)
        let (times, rest) = TimeRules.extract(c.text)
        let sentence = "Sentence: \"\(rest)\""
        func ask<T: Generable>(_ type: T.Type, _ prompt: String) async throws -> T {
            let s = LanguageModelSession(model: SystemLanguageModel.default, instructions: Self.narrowInstructions)
            return try await s.respond(to: prompt, generating: type, options: opts).content
        }
        let dest: NPlace, stops: [NStop]
        if strategy == "narrowsplit" {
            dest = try await ask(NPlace.self, sentence + "\nWhere does the trip end?")
            stops = try await ask(NStops.self, sentence + "\nThe trip ends at \"\(dest.words)\". Which other places does the driver explicitly ask to stop at?").stops
        } else {
            let trip = try await ask(NTrip.self, sentence)
            dest = trip.destination; stops = trip.stops
        }
        let mp = Self.modelPlace(dest)
        let d = StopRules.place(mp, utterance: c.text)
        var rules: [String: Any] = ["destination": d,
                                    "stops": StopRules.stops(stops.map(Self.modelStop), destination: d, destinationWords: dest.words, utterance: c.text)]
        var raw: [String: Any] = ["destination": StopRules.rawPlace(mp), "stops": StopRules.rawStops(stops.map(Self.modelStop))]
        for (k, v) in times.json { rules[k] = v; raw[k] = v }
        return (rules, raw)
    }
}
