import XCTest
@testable import LowbridgePlaces

final class SavedDestinationsTests: XCTestCase {
    private func p(_ name: String, _ i: Int) -> Place { Place(name: name, lat: 35 + Double(i) / 100, lon: -78) }
    private var saved: Places { Places(home: p("12 Elm Street", 1), work: p("Science Drive", 2), favourites: [p("Costco Wholesale", 3), p("Duke Chapel", 4)], recents: [p("Target", 5)]) }
    /// Stands in for the voice planner's comparison: the share of spoken words that start a word of the name.
    private func words(_ spoken: String, _ name: String) -> Double {
        let q = spoken.split(separator: " "), n = name.lowercased().split(separator: " ")
        return Double(q.filter { w in n.contains { $0.hasPrefix(w) } }.count) / Double(q.count)
    }
    private func match(_ s: String, in places: Places? = nil) -> [String] {
        (places ?? saved).savedDestinations(matching: s, similarity: words).map(\.name)
    }

    func testListsHomeWorkThenFavouritesAndNoRecents() {
        XCTAssertEqual(saved.savedDestinations.map(\.name), ["Home", "Work", "Costco Wholesale", "Duke Chapel"])
        XCTAssertEqual(saved.savedDestination(id: SavedDestination.homeID)?.place.name, "12 Elm Street")
        XCTAssertEqual(saved.savedDestination(id: p("Duke Chapel", 4).id)?.name, "Duke Chapel")
        XCTAssertNil(saved.savedDestination(id: "gone"))
    }

    func testHomeAndWorkWords() {
        for s in ["home", "Home.", "my house", "my home"] { XCTAssertEqual(match(s), ["Home"], s) }
        for s in ["work", "my office", "the office"] { XCTAssertEqual(match(s), ["Work"], s) }
    }

    func testHomeNeverFallsBackToAnotherPlace() {
        let places = Places(favourites: [p("Home Depot", 1), p("Work Out World", 2)])
        XCTAssertEqual(match("home", in: places), [])
        XCTAssertEqual(match("work", in: places), [])
        XCTAssertEqual(match("home depot", in: places), ["Home Depot"])
    }

    func testFavouriteByName() {
        XCTAssertEqual(match("costco"), ["Costco Wholesale"])
        XCTAssertEqual(match("my Duke Chapel"), ["Duke Chapel"])
        XCTAssertEqual(match("the airport"), [])
        XCTAssertEqual(match(""), [])
    }

    func testTwoEquallyCloseNamesAreBothReturned() {
        let places = Places(favourites: [p("Duke Hospital", 1), p("Duke Chapel", 2)])
        XCTAssertEqual(match("duke", in: places), ["Duke Hospital", "Duke Chapel"])
    }

    func testExactNameWinsOverCloseOnes() {
        let places = Places(favourites: [p("Duke Chapel Drive", 1), p("Duke Chapel", 2)])
        XCTAssertEqual(match("duke chapel", in: places), ["Duke Chapel"])
    }
}
