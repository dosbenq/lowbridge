import Foundation

// LB-065: the parsing pipeline of the LB-088 "narrowlex" strategy (91.4% of active fields on the fresh held-out set), moved
// out of the spike so the app and the spike share one copy. Narrow scope (issue 115): speech gives the destination, the stops
// (searched along the route) and explicit times; avoids, vehicle, day, order and origin come from the app, never from speech.
//
// The order is part of the gate result and must not change:
//   1. PhraseRules.stripAvoid           avoid phrases leave the sentence ("skip the toll road" is not a stop)
//   2. TimeRules.extract                explicit times come out by rule; the model sees the sentence without them
//   3. the model (TripModel)            destination + stops, one greedy call, no location question
//   4. PhraseRules.fix + brandStops     "X on the way to Y", "X and then home", corrections, qualifiers, "a <Brand>" stops
//   5. StopRules                        category retyping, grounding in the sentence, duplicates, `where` by rule, recovery

/// What the model said: the destination and the stops, as the driver's own words with a kind and (for a type of place) a category id.
public struct ModelAnswer: Sendable {
    public var destination: ModelPlace
    public var stops: [ModelStop]
    public init(destination: ModelPlace, stops: [ModelStop]) { self.destination = destination; self.stops = stops }
}

/// The sentence after steps 1 and 2.
public struct PreparedSentence: Sendable {
    /// The spoken text without avoid phrases.
    public let utterance: String
    /// `utterance` without the explicit times: what the model reads.
    public let rest: String
    public let times: SpokenTimes
    /// The model's prompt for this sentence.
    public var prompt: String { "Sentence: \"\(rest)\"" }
}

/// The parser's result: `request` is trip_request.md JSON (destination, stops and the explicit times only; the app fills the rest);
/// `raw` is the model's own answer in the same shape, without the stop rules (for comparison in the spike).
public struct ParsedTrip: @unchecked Sendable {
    public var request: [String: Any]
    public var raw: [String: Any]
    /// The driver asked to stop somewhere and no stop came out of it: the app says so instead of planning without it.
    public var missedStop = false
    public var destinationQuery: String? { (request["destination"] as? [String: Any])?["query"] as? String }
    public var stopCount: Int { (request["stops"] as? [[String: Any]])?.count ?? 0 }
    public var data: Data { (try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])) ?? Data("{}".utf8) }
}

public enum VoiceParseError: Error, Equatable, CustomStringConvertible {
    /// The on-device model cannot run (device, iOS version, Apple Intelligence off or still downloading).
    case modelUnavailable(String)
    /// The model ran and the rules found no destination in the sentence.
    case noDestination
    /// The model call failed or the output is not a usable request.
    case failed(String)
    /// A sentence the driver can read on the fallback card (no internal error text).
    public var message: String {
        switch self {
        case .modelUnavailable(let r): return r
        case .noDestination: return "I could not find a destination in that. Say where you want to go, or enter the trip yourself."
        case .failed: return "Say it again, or enter the trip yourself."
        }
    }
    public var description: String {
        if case .failed(let r) = self { return "failed: \(r)" }
        return message
    }
}

/// The step 3 seam: the on-device model on an iPhone, a scripted answer in the simulator and in tests.
public protocol TripModel: Sendable {
    func answer(for sentence: PreparedSentence) async throws -> ModelAnswer
}

public enum NarrowParser {
    public static func prepare(_ text: String) -> PreparedSentence {
        let utterance = PhraseRules.stripAvoid(text)
        let (times, rest) = TimeRules.extract(utterance)
        return PreparedSentence(utterance: utterance, rest: rest, times: times)
    }

    /// Steps 4 and 5 on the model's answer. Pure and deterministic: runs the same on Linux.
    public static func finish(_ s: PreparedSentence, answer: ModelAnswer) -> ParsedTrip {
        var (place, stops) = PhraseRules.fix(destination: answer.destination, stops: answer.stops, text: s.rest)
        for b in PhraseRules.brandStops(s.rest, destinationWords: place.words, stops: stops) {
            stops.append(ModelStop(ModelPlace(words: b, kind: .brand, category: "fuel"), where_: .onTheWay))
        }
        let d = StopRules.place(place, utterance: s.utterance)
        var request: [String: Any] = ["destination": d,
                                      "stops": StopRules.stops(stops, destination: d, destinationWords: place.words, utterance: s.utterance,
                                                               whereByRule: true, recover: true)]
        var raw: [String: Any] = ["destination": StopRules.rawPlace(answer.destination), "stops": StopRules.rawStops(answer.stops)]
        for (k, v) in s.times.json { request[k] = v; raw[k] = v }
        var trip = ParsedTrip(request: request, raw: raw)
        trip.missedStop = trip.stopCount == 0 && StopRules.asksForStop(destinationWords: place.words, utterance: s.utterance)
        return trip
    }

    /// Sentence in, trip out. Throws `VoiceParseError`.
    public static func parse(_ text: String, model: TripModel) async throws -> ParsedTrip {
        let s = prepare(text)
        guard !s.rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw VoiceParseError.noDestination }
        let answer: ModelAnswer
        do { answer = try await model.answer(for: s) } catch let e as VoiceParseError { throw e } catch { throw VoiceParseError.failed("\(error)") }
        let t = finish(s, answer: answer)
        guard let q = t.destinationQuery, !q.trimmingCharacters(in: .whitespaces).isEmpty, q.count <= 80 else { throw VoiceParseError.noDestination }
        return t
    }
}

/// A fixed answer, for the simulator (the model does not run there) and for tests: JSON
/// `{"destination": {"words": "...", "kind": "place|brand|category", "category": "fuel"}, "stops": [{...same...}]}`.
public struct ScriptedTripModel: TripModel {
    public let scripted: ModelAnswer
    public init(answer: ModelAnswer) { self.scripted = answer }

    public init?(json: String) {
        struct P: Decodable { var words: String; var kind: String?; var category: String? }
        struct A: Decodable { var destination: P; var stops: [P]? }
        guard let a = try? JSONDecoder().decode(A.self, from: Data(json.utf8)) else { return nil }
        func place(_ p: P) -> ModelPlace { ModelPlace(words: p.words, kind: PlaceKind(rawValue: p.kind ?? "place") ?? .place, category: p.category ?? "") }
        scripted = ModelAnswer(destination: place(a.destination), stops: (a.stops ?? []).map { ModelStop(place($0), where_: .onTheWay) })
    }

    public func answer(for sentence: PreparedSentence) async throws -> ModelAnswer { scripted }
}

/// Whether the on-device model can run here, with a reason the driver can read when it cannot.
public enum ModelStatus: Equatable {
    case available
    case unavailable(String)
}
