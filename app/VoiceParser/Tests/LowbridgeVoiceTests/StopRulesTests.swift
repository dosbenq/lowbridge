import XCTest
@testable import LowbridgeVoice

// Dev-set and new phrases only; no gate sentence is a test (the gate set was read before the rules were written).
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

    func testWhereByRule() {
        func wh(_ u: String, _ words: [String]) -> [String] {
            let stops = words.map { ["query": $0, "kind": "brand"] as [String: Any] }
            return StopRules.assignWhere(stops, spokenWords: words, utterance: u).map { $0["where"] as! String }
        }
        XCTAssertEqual(wh("going to Southpoint, I also need a Home Depot near there", ["Home Depot"]), ["near_destination"])
        XCTAssertEqual(wh("take me to the Raleigh Convention Center, and somewhere to park near the building", ["somewhere to park"]),
                       ["near_destination"])
        XCTAssertEqual(wh("I'm going to Fuquay-Varina and I need to hit an ATM before I get there", ["ATM"]), ["on_the_way"])
        XCTAssertEqual(wh("take me to Garner, stop at a Wendy's and then a CVS, in that order", ["Wendy's", "CVS"]), ["on_the_way", "on_the_way"])
        XCTAssertEqual(wh("head to the lake, get gas on the way and a hotel close to the lake", ["gas", "a hotel"]), ["on_the_way", "near_destination"])
        XCTAssertEqual(wh("drive to the arena and find food within 2 miles of where we're going", ["food"]), ["near_destination"])
    }

    func testFillerBeforeCategoryWords() {
        XCTAssertEqual(StopRules.category(for: "like a donut place"), "bakery")
        XCTAssertEqual(StopRules.cleanQuery("like a Panera"), "Panera")
    }

    func testCategoryRecovery() {
        let u = "drive me to Jordan Lake and find a grocery store on the way, and gas"
        let got = StopRules.stops([], destination: ["query": "Jordan Lake", "kind": "place"], destinationWords: "Jordan Lake",
                                  utterance: u, whereByRule: true, recover: true)
        XCTAssertEqual(got.map { $0["query"] as! String }, ["grocery", "fuel"])
        // not from inside the destination, not twice, not from ambiguous words
        XCTAssertTrue(StopRules.recoverCategories([], destinationWords: "Duke University Hospital", utterance: "uh, er, take me to Duke University Hospital").isEmpty)
        XCTAssertTrue(StopRules.recoverCategories([["query": "fuel", "kind": "category"]], destinationWords: "Wilson",
                                                  utterance: "take me to Wilson and get me gas").isEmpty)
        XCTAssertTrue(StopRules.recoverCategories([], destinationWords: "Cary", utterance: "take me to Cary, grab lunch, snacks too").isEmpty)
        XCTAssertTrue(StopRules.recoverCategories([], destinationWords: "Falls Lake", utterance: "from Duke University Hospital take me to Falls Lake").isEmpty)
        XCTAssertEqual(StopRules.recoverCategories([], destinationWords: "Apex", utterance: "Apex, and an ATM first").map { $0.1 }, ["atm"])
        let park = StopRules.stops([], destination: ["query": "Raleigh Convention Center", "kind": "place"], destinationWords: "Raleigh Convention Center",
                                   utterance: "take me to the Raleigh Convention Center, and somewhere to park near the building", whereByRule: true, recover: true)
        XCTAssertEqual(park.first as NSDictionary?, ["query": "parking", "kind": "category", "where": "near_destination"])
    }

    // Natural ways of asking for a charging stop, which were dropped without a word.
    func testChargingWordingKeepsTheStop() {
        for u in ["drive to Sacramento and stop to charge", "drive to Sacramento and stop for charging", "drive to Sacramento, charge on the way",
                  "drive to Sacramento with a charging stop", "drive to Sacramento and stop to charge the car", "drive to Sacramento and stop to recharge"] {
            let got = StopRules.stops([], destination: ["query": "Sacramento", "kind": "place"], destinationWords: "Sacramento", utterance: u,
                                      recover: true)
            XCTAssertEqual(got.map { $0["query"] as? String }, ["ev_charging"], u)
        }
        XCTAssertEqual(StopRules.category(for: "a charging stop"), "ev_charging")
    }

    func testAsksForStop() {
        func asks(_ u: String, _ d: String = "Cary") -> Bool { StopRules.asksForStop(destinationWords: d, utterance: u) }
        XCTAssertTrue(asks("take me to Cary and stop for a widget"))
        XCTAssertTrue(asks("take me to Cary, swing by my cousin's"))
        XCTAssertFalse(asks("take me to Cary"))
        XCTAssertFalse(asks("take me to Cary without stopping"))
        XCTAssertFalse(asks("take me to Cary, no need to stop"))
        XCTAssertFalse(asks("take me to the bus stop on Main Street"))
        XCTAssertFalse(asks("take me to Stop and Shop", "Stop and Shop"))
    }
}
