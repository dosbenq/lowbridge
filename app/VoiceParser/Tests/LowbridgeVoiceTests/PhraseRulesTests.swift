import XCTest
@testable import LowbridgeVoice

// LB-088: dev-set sentences (tests/voice/dev_requests.jsonl) and new phrases. No gate or fresh sentence is a test.
final class PhraseRulesTests: XCTestCase {
    func p(_ w: String, _ k: PlaceKind = .place, _ c: String = "fuel") -> ModelPlace { ModelPlace(words: w, kind: k, category: c) }
    func s(_ w: String, _ k: PlaceKind = .brand, _ c: String = "fuel") -> ModelStop { ModelStop(p(w, k, c), where_: .onTheWay) }

    /// The full rule chain as in Narrow.swift, from a model answer to trip_request.md JSON.
    func run(_ text: String, _ dest: ModelPlace, _ stops: [ModelStop]) -> (dest: [String: Any], stops: [[String: Any]]) {
        let u = PhraseRules.stripAvoid(text)
        let rest = TimeRules.extract(u).rest
        var (d, st) = PhraseRules.fix(destination: dest, stops: stops, text: rest)
        for b in PhraseRules.brandStops(rest, destinationWords: d.words, stops: st) { st.append(s(b)) }
        let dj = StopRules.place(d, utterance: u)
        return (dj, StopRules.stops(st, destination: dj, destinationWords: d.words, utterance: u, whereByRule: true, recover: true))
    }

    func q(_ r: (dest: [String: Any], stops: [[String: Any]])) -> String {
        ([r.dest] + r.stops).map { "\($0["query"]!)/\($0["kind"]!)" + (($0["where"] as? String) == "near_destination" ? "/near" : "") }
            .joined(separator: ", ")
    }

    func testAvoidPhrasesAreRemoved() {
        XCTAssertEqual(PhraseRules.stripAvoid("take me to Rolesville and skip the toll road"), "take me to Rolesville")
        XCTAssertEqual(PhraseRules.stripAvoid("going to Wendell, get coffee on the way, and don't take 540"), "going to Wendell, get coffee on the way")
        XCTAssertEqual(PhraseRules.stripAvoid("Zebulon please, no highways, stay off the interstate"), "Zebulon please")
        XCTAssertEqual(PhraseRules.stripAvoid("Smithfield, interstates are fine but I don't want to pay tolls"), "Smithfield")
        XCTAssertEqual(PhraseRules.stripAvoid("take me to Fayetteville and no toll roads"), "take me to Fayetteville")
        XCTAssertEqual(PhraseRules.stripAvoid("avoid I-40 and get me to Cary, gas on the way"), "get me to Cary, gas on the way")
        // not an avoid phrase
        for t in ["no wait, Apex", "skip the coffee", "take me to Highway 55 Bistro", "I need 40 bucks from an ATM"] {
            XCTAssertEqual(PhraseRules.stripAvoid(t), t)
        }
    }

    func testAvoidPhraseIsNeverAStop() {
        let r = run("take me to Rolesville and skip the toll road", p("Rolesville"), [s("toll road")])
        XCTAssertEqual(q(r), "Rolesville/place")
    }

    func testOnTheWayTo() {
        XCTAssertEqual(q(run("Lowe's Foods on the way to Hillsborough", p("Lowe's Foods", .brand), [])),
                       "Hillsborough/place, Lowe's Foods/brand")
        XCTAssertEqual(q(run("a Food Lion on the way to Knightdale", p("Food Lion", .brand), [s("Knightdale", .place)])),
                       "Knightdale/place, Food Lion/brand")
        XCTAssertEqual(q(run("um, coffee on my way to the office", p("coffee", .category, "coffee"), [])), "office/place, coffee/category")
        XCTAssertEqual(q(run("I wanna grab gas on the way over to Mebane", p("gas", .category), [])), "Mebane/place, fuel/category")
        XCTAssertEqual(q(run("Bojangles on the way home please", p("Bojangles", .brand), [])), "home/place, Bojangles/brand")
        XCTAssertEqual(q(run("leave in 10 minutes, ATM on the way to Garner", p("ATM", .category, "atm"), [])), "Garner/place, atm/category")
        // the model already right: nothing changes
        XCTAssertEqual(q(run("swing by a Dunkin' on the way to Wake Forest", p("Wake Forest"), [s("Dunkin'")])), "Wake Forest/place, Dunkin'/brand")
        // "on the way" without "to" is not the shape
        XCTAssertEqual(q(run("drive me to Jordan Lake and find a grocery store on the way", p("Jordan Lake"), [s("grocery store", .category, "grocery")])),
                       "Jordan Lake/place, grocery/category")
    }

    func testThenHome() {
        XCTAssertEqual(q(run("pharmacy and then home", p("pharmacy", .category, "pharmacy"), [])), "home/place, pharmacy/category")
        XCTAssertEqual(q(run("swing by the Harris Teeter then home", p("Harris Teeter", .brand), [])), "home/place, Harris Teeter/brand")
        XCTAssertEqual(q(run("stop at a Sheetz, then take me to Sanford", p("Sheetz", .brand), [])), "Sanford/place, Sheetz/brand")
        XCTAssertEqual(q(run("okay so car wash first and then work", p("car wash", .category, "car_wash"), [])), "work/place, car_wash/category")
        XCTAssertEqual(q(run("closest gas station and then back home", p("closest gas station", .category), [])), "home/place, fuel/category")
        // "then a CVS" is a second stop, not the destination
        XCTAssertEqual(q(run("take me to Garner, stop at a Wendy's and then a CVS, in that order", p("Garner"), [s("Wendy's"), s("CVS")])),
                       "Garner/place, Wendy's/brand, CVS/brand")
    }

    func testBrandStops() {
        XCTAssertEqual(q(run("heading to Clayton, I need a Walgreens", p("Clayton"), [])), "Clayton/place, Walgreens/brand")
        XCTAssertEqual(q(run("take me to Morrisville, uh, gotta hit a Chick-fil-A", p("Morrisville"), [])), "Morrisville/place, Chick-fil-A/brand")
        XCTAssertEqual(q(run("going to Lake Crabtree, and I need an Exxon near there", p("Lake Crabtree"), [])),
                       "Lake Crabtree/place, Exxon/brand/near")
        // not a brand: the destination, a category word in capitals, a covered stop
        XCTAssertTrue(PhraseRules.brandStops("take me to a Costco", destinationWords: "Costco", stops: []).isEmpty)
        XCTAssertTrue(PhraseRules.brandStops("Apex, and an ATM first", destinationWords: "Apex", stops: []).isEmpty)
        XCTAssertTrue(PhraseRules.brandStops("Wake Forest and a Dunkin' first", destinationWords: "Wake Forest", stops: [s("Dunkin'")]).isEmpty)
    }

    func testEatNearTheDestination() {
        XCTAssertEqual(q(run("drive to the Durham Bulls Athletic Park and let's get a bite near the park", p("Durham Bulls Athletic Park"), [])),
                       "Durham Bulls Athletic Park/place, restaurant/category/near")
        XCTAssertEqual(q(run("take me to Midtown Park, we want to eat somewhere close to there", p("Midtown Park"), [])),
                       "Midtown Park/place, restaurant/category/near")
    }

    func testQualifiersAreKept() {
        XCTAssertEqual(q(run("take me to RDU, uh, terminal 1", p("RDU"), [])), "RDU terminal 1/place")
        XCTAssertEqual(q(run("drop me off at Carter-Finley Stadium, gate 3", p("Carter-Finley Stadium"), [])), "Carter-Finley Stadium gate 3/place")
        XCTAssertEqual(q(run("the Costco in Durham please", p("Costco", .brand), [])), "Costco in Durham/brand")
        XCTAssertEqual(q(run("take me to Clayton and stop at the Target in Garner on the way", p("Clayton"), [s("Target")])),
                       "Clayton/place, Target in Garner/brand")
        // already there, or not a qualifier
        XCTAssertEqual(q(run("I'm driving to the Lowe's in Cary", p("Lowe's in Cary", .brand), [])), "Lowe's in Cary/brand")
        XCTAssertEqual(q(run("take me to Cary in 20 minutes", p("Cary"), [])), "Cary/place")
        XCTAssertEqual(q(run("go to Apex in the morning", p("Apex"), [])), "Apex/place")
    }

    func testKnownChainsAreBrands() {
        for b in ["Food Lion", "Lowe's Foods", "Harris Teeter", "Costco in Durham", "the Home Depot", "CVS", "Panera", "Bojangles", "Lowe's in Cary"] {
            XCTAssertTrue(KnownBrands.isBrand(b), b)
        }
        for b in ["Knightdale", "Duke Gardens", "Jordan Lake", "Carter-Finley Stadium", "office", "home"] { XCTAssertFalse(KnownBrands.isBrand(b), b) }
        XCTAssertEqual(q(run("a Food Lion on the way to Knightdale", p("Knightdale"), [s("Food Lion", .place)])), "Knightdale/place, Food Lion/brand")
        XCTAssertEqual(q(run("the Costco in Durham please", p("Costco in Durham"), [])), "Costco in Durham/brand")
    }

    func testDestinationCorrection() {
        XCTAssertEqual(q(run("take me to Cary, no wait, Apex", p("Apex"), [s("Cary", .place)])), "Apex/place")
        XCTAssertEqual(q(run("take me to Cary, no wait, Apex", p("Cary"), [])), "Apex/place")
        XCTAssertEqual(q(run("take me to Cary, no wait, Apex", p("Cary"), [s("Apex", .place)])), "Apex/place")
        // a time correction leaves the destination alone
        XCTAssertEqual(q(run("get me to Duke Gardens by 3, I mean 3:30", p("Duke Gardens"), [])), "Duke Gardens/place")
        XCTAssertEqual(q(run("get me to the airport by 5, actually make that 5:45 in the evening", p("airport"), [])), "airport/place")
    }

    func testMoreDevPhrasings() {
        XCTAssertEqual(q(run("need to stop at a BP on my way to Fuquay", p("BP", .brand), [])), "Fuquay/place, BP/brand")
        XCTAssertEqual(q(run("grab some groceries then head home", p("groceries", .category, "grocery"), [])), "home/place, grocery/category")
        XCTAssertEqual(q(run("take me to downtown Raleigh, skip the beltline", p("downtown Raleigh"), [s("beltline", .place)])), "downtown Raleigh/place")
        XCTAssertEqual(q(run("Panera, then over to Duke Chapel", p("Panera", .brand), [])), "Duke Chapel/place, Panera/brand")
        XCTAssertEqual(q(run("RDU terminal 2 please, avoid tolls", p("RDU"), [])), "RDU terminal 2/place")
        XCTAssertEqual(q(run("I need to grab something to eat on the way to Chapel Hill", p("something to eat", .category, "restaurant"), [])),
                       "Chapel Hill/place, restaurant/category")
        XCTAssertEqual(q(run("take me to the Target, sorry, the Walmart in Garner", p("Target", .brand), [])), "Walmart in Garner/brand")
    }
}
