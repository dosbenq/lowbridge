import XCTest
@testable import VoiceRules

// Dev-set and new phrases only (no gate sentences).
final class StopRulesTests: XCTestCase {
    func testCategoryWords() {
        XCTAssertEqual(StopRules.category(for: "a gas station"), "fuel")
        XCTAssertEqual(StopRules.category(for: "donut place"), "bakery")
        XCTAssertEqual(StopRules.category(for: "the closest pharmacy"), "pharmacy")
        XCTAssertEqual(StopRules.category(for: "somewhere to park"), "parking")
        XCTAssertEqual(StopRules.category(for: "ATM"), "atm")
        XCTAssertEqual(StopRules.category(for: "fast food place"), "fast_food")
        XCTAssertNil(StopRules.category(for: "Duke University Hospital"))
        XCTAssertNil(StopRules.category(for: "Lowe's Foods"))
        XCTAssertNil(StopRules.category(for: "Panera"))
    }

    func testLexiconCoversExactlyTheCategoryIds() {
        let ids = ["fuel", "ev_charging", "coffee", "pharmacy", "restaurant", "fast_food", "pizza", "bakery", "ice_cream", "grocery",
                   "convenience", "restroom", "bank", "hospital", "car_wash", "atm", "parking", "hotel"]
        XCTAssertEqual(StopRules.lexicon.map(\.0), ids)
    }

    func testDestinationMapping() {
        let u = "find me the closest pharmacy, uh, I need it now"
        XCTAssertEqual(StopRules.place(ModelPlace(words: "the closest pharmacy", kind: .place, category: "fuel"), utterance: u) as NSDictionary,
                       ["query": "pharmacy", "kind": "category"])
        let v = "I'm going to the Lowe's in Cary"
        XCTAssertEqual(StopRules.place(ModelPlace(words: "Lowe's in Cary", kind: .category, category: "grocery"), utterance: v) as NSDictionary,
                       ["query": "Lowe's in Cary", "kind": "brand"])
        XCTAssertEqual(StopRules.place(ModelPlace(words: "my office", kind: .place, category: "fuel"), utterance: "take me to my office") as NSDictionary,
                       ["query": "office", "kind": "place"])
    }

    func testInventedAndRepeatedStopsAreDropped() {
        let u = "drive me to Jordan Lake and find a grocery store on the way"
        let dest = ["query": "Jordan Lake", "kind": "place"]
        let model = [
            ModelStop(ModelPlace(words: "grocery store", kind: .category, category: "grocery"), where_: .onTheWay),
            ModelStop(ModelPlace(words: "home", kind: .place, category: "fuel"), where_: .onTheWay),            // invented
            ModelStop(ModelPlace(words: "Jordan Lake", kind: .place, category: "fuel"), where_: .nearDestination), // the destination
            ModelStop(ModelPlace(words: "coffee", kind: .category, category: "coffee"), where_: .onTheWay),       // not said
            ModelStop(ModelPlace(words: "a grocery store", kind: .place, category: "fuel"), where_: .onTheWay),   // duplicate
        ]
        let got = StopRules.stops(model, destination: dest, destinationWords: "Jordan Lake", utterance: u)
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0] as NSDictionary, ["query": "grocery", "kind": "category", "where": "on_the_way"])
    }

    func testCategoryInsideTheDestinationIsNotAStop() {
        let u = "take me to Duke University Hospital"
        let model = [ModelStop(ModelPlace(words: "hospital", kind: .category, category: "hospital"), where_: .nearDestination)]
        XCTAssertTrue(StopRules.stops(model, destination: ["query": "Duke University Hospital", "kind": "place"],
                                      destinationWords: "Duke University Hospital", utterance: u).isEmpty)
    }

    func testBrandStopKeepsSpokenName() {
        let u = "I'm headed to Wake Forest and, um, want to swing by a Dunkin' first"
        let model = [ModelStop(ModelPlace(words: "a Dunkin'", kind: .brand, category: "coffee"), where_: .onTheWay)]
        let got = StopRules.stops(model, destination: ["query": "Wake Forest", "kind": "place"], destinationWords: "Wake Forest", utterance: u)
        XCTAssertEqual(got.first as NSDictionary?, ["query": "Dunkin'", "kind": "brand", "where": "on_the_way"])
    }
}
