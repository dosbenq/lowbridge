import XCTest
@testable import LowbridgeVoice

// LB-065: the pipeline around the model call, with a scripted model answer (the model itself runs only on an iPhone).
// Sentences are made up for this file; none comes from the gate or the fresh held-out set.
final class NarrowParserTests: XCTestCase {
    private func answer(_ dest: String, _ kind: PlaceKind = .place, stops: [(String, PlaceKind, String)] = []) -> ScriptedTripModel {
        ScriptedTripModel(answer: ModelAnswer(destination: ModelPlace(words: dest, kind: kind, category: ""),
                                              stops: stops.map { ModelStop(ModelPlace(words: $0.0, kind: $0.1, category: $0.2), where_: .onTheWay) }))
    }
    private func stops(_ t: ParsedTrip) -> [[String: Any]] { t.request["stops"] as? [[String: Any]] ?? [] }

    func testDestinationStopAndExplicitTime() async throws {
        let t = try await NarrowParser.parse("Take me to Riverside Park, I need gas on the way and I have to be there by 7:30 PM",
                                             model: answer("Riverside Park", stops: [("gas", .category, "fuel")]))
        XCTAssertEqual((t.request["destination"] as? [String: Any])?["query"] as? String, "Riverside Park")
        XCTAssertEqual(stops(t).first?["query"] as? String, "fuel")
        XCTAssertEqual(stops(t).first?["kind"] as? String, "category")
        XCTAssertEqual(stops(t).first?["where"] as? String, "on_the_way")
        XCTAssertEqual(t.request["arrive_by"] as? String, "19:30")
    }

    func testNoTimeMeansLeaveNow() async throws {
        let t = try await NarrowParser.parse("Navigate to Maple Street Library", model: answer("Maple Street Library"))
        XCTAssertNil(t.request["arrive_by"]); XCTAssertNil(t.request["depart_at"])
        XCTAssertEqual(t.stopCount, 0)
    }

    func testSpeechNeverSetsAvoidVehicleOrder() async throws {
        let t = try await NarrowParser.parse("Go to Maple Street Library, skip the toll road", model: answer("Maple Street Library", stops: [("toll road", .place, "")]))
        for k in ["avoid", "vehicle", "order", "day", "origin", "fuel_range_mi"] { XCTAssertNil(t.request[k], k) }
        XCTAssertEqual(t.stopCount, 0, "an avoid phrase is not a stop")
    }

    func testAStopThatCannotBePlacedIsFlagged() async throws {
        let dropped = try await NarrowParser.parse("Take me to Maple Street Library and stop for a widget",
                                                   model: answer("Maple Street Library", stops: [("thingamajig", .place, "")]))
        XCTAssertEqual(dropped.stopCount, 0); XCTAssertTrue(dropped.missedStop)
        let charging = try await NarrowParser.parse("Drive to Maple Street Library and stop to charge", model: answer("Maple Street Library"))
        XCTAssertEqual(stops(charging).map { $0["query"] as? String }, ["ev_charging"]); XCTAssertFalse(charging.missedStop)
        let plain = try await NarrowParser.parse("Take me to Maple Street Library", model: answer("Maple Street Library"))
        XCTAssertFalse(plain.missedStop)
    }

    func testInventedStopIsDropped() async throws {
        let t = try await NarrowParser.parse("Take me to Maple Street Library", model: answer("Maple Street Library", stops: [("Birchwood Diner", .place, "")]))
        XCTAssertEqual(t.stopCount, 0)
    }

    func testEmptyDestinationThrows() async {
        do { _ = try await NarrowParser.parse("um", model: answer("")); XCTFail("expected an error") }
        catch { XCTAssertEqual(error as? VoiceParseError, .noDestination) }
        do { _ = try await NarrowParser.parse("", model: answer("x")); XCTFail("expected an error") }
        catch { XCTAssertEqual(error as? VoiceParseError, .noDestination) }
    }

    func testModelErrorsAreReported() async {
        struct Down: TripModel { func answer(for s: PreparedSentence) async throws -> ModelAnswer { throw VoiceParseError.modelUnavailable("off") } }
        struct Boom: TripModel { struct E: Error {}; func answer(for s: PreparedSentence) async throws -> ModelAnswer { throw E() } }
        do { _ = try await NarrowParser.parse("take me to Maple Street Library", model: Down()); XCTFail() }
        catch { XCTAssertEqual(error as? VoiceParseError, .modelUnavailable("off")) }
        do { _ = try await NarrowParser.parse("take me to Maple Street Library", model: Boom()); XCTFail() }
        catch { guard case .failed = error as? VoiceParseError else { return XCTFail("\(error)") } }
    }

    func testScriptedModelJSON() async throws {
        let m = try XCTUnwrap(ScriptedTripModel(json: #"{"destination":{"words":"Maple Street Library"},"stops":[{"words":"coffee","kind":"category","category":"coffee"}]}"#))
        let t = try await NarrowParser.parse("take me to Maple Street Library and grab some coffee", model: m)
        XCTAssertEqual(stops(t).first?["query"] as? String, "coffee")
        XCTAssertNil(ScriptedTripModel(json: "not json"))
    }

    func testNoModelOffApple() {
        #if !canImport(FoundationModels)
        XCTAssertNil(VoiceModel.onDevice())
        XCTAssertNotEqual(VoiceModel.status, .available)
        #endif
    }
}

/// "Take me to the nearest IHOP": whatever kind the model picks, a chain is a brand, so the solver takes the nearest of its branches.
final class NearestPlaceTests: XCTestCase {
    func parsed(_ sentence: String, _ words: String, kind: PlaceKind) -> [String: Any]? {
        let model = ModelAnswer(destination: ModelPlace(words: words, kind: kind, category: "restaurant"), stops: [])
        return NarrowParser.finish(NarrowParser.prepare(sentence), answer: model).request["destination"] as? [String: Any]
    }

    func testTheNearestChainIsThatBrand() {
        for (words, kind) in [("nearest IHOP", PlaceKind.brand), ("the nearest IHOP", .place), ("IHOP", .brand)] {
            let d = parsed("take me to the nearest IHOP", words, kind: kind)
            XCTAssertEqual(d?["query"] as? String, "IHOP", words)
            XCTAssertEqual(d?["kind"] as? String, "brand", words)
        }
        let w = parsed("take me to the closest Whataburger", "the closest Whataburger", kind: .place)
        XCTAssertEqual(w?["query"] as? String, "Whataburger")
        XCTAssertEqual(w?["kind"] as? String, "brand")
    }

    func testTheNearestKindOfPlaceIsItsCategory() {
        let d = parsed("take me to the nearest gas station", "nearest gas station", kind: .place)
        XCTAssertEqual(d?["query"] as? String, "fuel")
        XCTAssertEqual(d?["kind"] as? String, "category")
    }
}
