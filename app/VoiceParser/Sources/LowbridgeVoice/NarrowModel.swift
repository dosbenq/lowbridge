import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// The on-device model of the narrow parser (LB-088 "narrowlex"): Apple's Foundation Models, guided generation of the
// destination and up to 4 stops, greedy sampling. Guides and instructions name no place, brand or example word (LB-061 saw
// schema examples leak into outputs); tests/test_voice_score.py::test_narrow_prompts_name_no_test_query checks this file.
// Behind `#if canImport(FoundationModels)` so the package builds on Linux; `@available` because the app targets iOS 17.

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *) @Generable public enum GCategory: String {
    case fuel, ev_charging, coffee, pharmacy, restaurant, fast_food, pizza, bakery
    case ice_cream, grocery, convenience, restroom, bank, hospital, car_wash, atm, parking, hotel
}

@available(iOS 26.0, macOS 26.0, *) @Generable enum NKind: String {
    case specificPlace
    case brandOrChain
    case typeOfPlace
}

@available(iOS 26.0, macOS 26.0, *) @Generable struct NStopNoWhere {
    @Guide(description: "The driver's own words for this stop, copied from the sentence.")
    var words: String
    var kind: NKind
    @Guide(description: "Used only when kind is typeOfPlace: the category that matches the driver's words.")
    var category: GCategory
}

@available(iOS 26.0, macOS 26.0, *) @Generable struct NPlaceOnly {
    @Guide(description: "The driver's own words for this place, copied from the sentence.")
    var words: String
    var kind: NKind
    @Guide(description: "Used only when kind is typeOfPlace: the category that matches the driver's words.")
    var category: GCategory
}

@available(iOS 26.0, macOS 26.0, *) @Generable struct NTripNoWhere {
    @Guide(description: "The place where the trip ends.")
    var destination: NPlaceOnly
    @Guide(description: "Other places the driver explicitly asks to stop at. Empty when the driver asks for no stop.", .maximumCount(4))
    var stops: [NStopNoWhere]
}

@available(iOS 26.0, macOS 26.0, *)
public struct FoundationTripModel: TripModel {
    public init() {}

    public static let instructions = """
    You read one sentence that a driver said to a car's navigation app and fill in a short form. Copy the driver's words exactly; never correct, translate or add words. Fill in only what the sentence says.
    The destination is the place where the trip ends.
    A stop is a different place that the driver explicitly asks to visit on the way or near the destination. Many sentences ask for no stop, and then the list of stops is empty. The destination is never a stop. Never add a stop the driver did not ask for.
    kind: specificPlace for a named place, town, street, building, park or venue; brandOrChain for the name of a business with many branches; typeOfPlace for a generic kind of business or service that has no name.
    """
    /// The "X on the way to Y" shape, with no place names.
    public static let destinationHint = "\nWhen the sentence says one place is on the way to another place, the place after \"to\" is the destination and the other one is a stop."

    static func kind(_ k: NKind) -> PlaceKind { k == .specificPlace ? .place : (k == .brandOrChain ? .brand : .category) }

    public static var status: ModelStatus {
        switch SystemLanguageModel.default.availability {
        case .available: return .available
        case .unavailable(let why):
            switch why {
            case .deviceNotEligible: return .unavailable("This iPhone does not support Apple Intelligence, which reads the trip you say.")
            case .appleIntelligenceNotEnabled: return .unavailable("Apple Intelligence is off. Turn it on in Settings to plan a trip by voice.")
            case .modelNotReady: return .unavailable("Apple Intelligence is still getting ready on this iPhone. Try again in a few minutes.")
            @unknown default: return .unavailable("The on-device model is not available.")
            }
        }
    }

    public func answer(for sentence: PreparedSentence) async throws -> ModelAnswer {
        if case .unavailable(let r) = Self.status { throw VoiceParseError.modelUnavailable(r) }
        let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: Self.instructions + Self.destinationHint)
        #if compiler(>=6.4)  // Xcode 27 renamed the argument; GitHub's runners build with Xcode 26
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        let trip = try await session.respond(to: sentence.prompt, generating: NTripNoWhere.self, options: options).content
        func place(_ w: String, _ k: NKind, _ c: GCategory) -> ModelPlace { ModelPlace(words: w, kind: Self.kind(k), category: c.rawValue) }
        return ModelAnswer(destination: place(trip.destination.words, trip.destination.kind, trip.destination.category),
                           stops: trip.stops.map { ModelStop(place($0.words, $0.kind, $0.category), where_: .onTheWay) })
    }
}
#endif

public enum VoiceModel {
    /// The state of the on-device model on this platform and OS.
    public static var status: ModelStatus {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) { return FoundationTripModel.status }
        return .unavailable("Planning a trip by voice needs iOS 26 or later.")
        #else
        return .unavailable("The on-device model is not available on this platform.")
        #endif
    }

    /// The on-device model, or nil when the OS has none.
    public static func onDevice() -> TripModel? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) { return FoundationTripModel() }
        #endif
        return nil
    }
}
