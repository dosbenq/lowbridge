import LowbridgeRegions
import XCTest
@testable import LowbridgeSearch

/// NAV-4: search over the packed US set. `us-set` is made by scripts/ww/make_search_fixture.py: Seattle, Bellevue, Austin and DC, one shard each.
final class PlaceFinderTests: XCTestCase {
    let seattle = Coordinate(lat: 47.6062, lon: -122.3321), pack = Bundle.module.resourceURL!.appending(path: "us-set")
    var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appending(path: "placefinder-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// Reads the fixture; can be switched off (no connection) or made to damage the shards.
    final class Server: @unchecked Sendable {
        let root: URL, lock = NSLock()
        var offline = false, corrupt = false, reads = 0
        init(_ root: URL) { self.root = root }
        struct Source: ByteSource {
            let server: Server, name: String
            func read(offset: UInt64, length: Int) async throws -> Data {
                let (off, bad) = server.lock.withLock { server.reads += 1; return (server.offline, server.corrupt) }
                if off { throw URLError(.notConnectedToInternet) }
                var d = try await FileByteSource(url: server.root.appending(path: name)).read(offset: offset, length: length)
                if bad, d.starts(with: [0xFD, 0x37, 0x7A]) { d[d.startIndex + 100] ^= 0xFF }
                return d
            }
        }
    }
    func archive(_ s: Server) -> ShardArchive { ShardArchive(version: "v1", cache: TileDiskCache(directory: dir)) { Server.Source(server: s, name: $0) } }
    func finder() -> PlaceFinder { PlaceFinder(archive: archive(Server(pack))) }
    func names(_ f: PlaceFinder, _ text: String, _ at: Coordinate? = nil) async throws -> [String] {
        try await f.search(SearchQuery(text: text, focus: at ?? seattle, limit: 6)).results.map(\.name)
    }

    func testPlacesAroundAPointAreClosestFirstAndStartWithTheNearest() async throws {
        let f = finder()
        let found = try await f.search(SearchQuery(text: "Space Needle", focus: seattle, limit: 1))
        let c = try XCTUnwrap(found.results.first).location
        let around = try await f.places(around: c, withinM: 2000)
        let nearest = try await f.place(at: c, withinM: 2000)
        XCTAssertEqual(around.first?.result.id, nearest?.result.id)
        XCTAssertGreaterThan(around.count, 1)
        let metres = around.compactMap { $0.result.distanceM.map { round($0) } }
        XCTAssertEqual(metres, metres.sorted())
        XCTAssertTrue(metres.allSatisfy { $0 <= 2000 })
    }

    // MARK: the queries of the story

    func testPlaceNearTheUser() async throws {
        let a = try await finder().search(SearchQuery(text: "Space Needle", focus: seattle, limit: 6))
        XCTAssertEqual(a.results.first?.name, "Space Needle")
        XCTAssertLessThan(a.results.first?.distanceM ?? .infinity, 3000)
        XCTAssertTrue(a.isComplete)
        XCTAssertGreaterThan(a.fetched, 0)
    }

    func testAddressInAnotherCity() async throws {
        let f = finder()
        for q in ["1600 Pennsylvania Ave Washington DC", "1600 Pennsylvania Ave, Washington, DC", "1600 pennsylvania ave nw washington d.c.", "1600 Pennsylvania Avenue NW, Washington, DC 20500",
                  "1600 pennsylvania ave 20500",
                  "1600 Pennsylvania Ave, Washington, DC 20599"] {
            let r = try await f.search(SearchQuery(text: q, focus: seattle, limit: 6)).results.first
            XCTAssertEqual(r?.name, "1600 Pennsylvania Avenue Northwest", q)
            XCTAssertEqual(r?.distanceM ?? 0, 3_740_000, accuracy: 60_000, q)   // from the user, not from the town
        }
    }

    func testCategoryInAnotherCity() async throws {
        let f = finder()
        for q in ["coffee in austin", "coffee in austin tx", "coffee austin", "coffee near Austin, Texas"] {
            let a = try await f.search(SearchQuery(text: q, focus: seattle, limit: 6))
            XCTAssertEqual(Set(a.results.prefix(2).map(\.name)), ["Lone Star Roasters", "Bat Bridge Coffee"], q)   // both downtown
            XCTAssertEqual(a.results.dropFirst(2).first?.name, "Starbucks", q)
            XCTAssertEqual(a.results.first?.category, "coffee", q)
        }
    }

    // MARK: around the user (US-17)

    func testNearestCategoryPhrases() async throws {
        let f = finder()
        let gas = try await names(f, "nearest gas"), atm = try await names(f, "ATM near me"), coffee = try await names(f, "coffee")
        XCTAssertEqual(gas.first, "Shell")
        XCTAssertEqual(atm.first, "Harbor Credit Union")
        XCTAssertEqual(coffee, ["Emerald Beans", "Starbucks"])   // two shards, nearest first
    }

    func testBrandHereAndThere() async throws {
        let f = finder()
        let here = try await f.search(SearchQuery(text: "starbucks", focus: seattle, limit: 6)).results
        XCTAssertEqual(here.first?.context, "Bellevue 98004")
        let there = try await f.search(SearchQuery(text: "starbucks austin tx", focus: seattle, limit: 6)).results
        XCTAssertEqual(there.first?.context, "Austin 78704")
    }

    func testSameAddressHereAndThere() async throws {
        let f = finder()
        let here = try await names(f, "500 pine st"), there = try await f.search(SearchQuery(text: "20 pine st austin tx", focus: seattle, limit: 6)).results
        XCTAssertEqual(here.first, "500 Pine Street")
        XCTAssertEqual(there.first?.context, "Austin 78702")
    }

    func testTheNamedTownDecidesBetweenDoors() async throws {
        let f = finder()
        for q in ["700 harrison st seattle", "700 Harrison St, Seattle, WA", "700 harrison st"] {
            let r = try await f.search(SearchQuery(text: q, focus: seattle, limit: 6)).results.first
            XCTAssertEqual(r?.context, "98109", q)   // its row has no town; the door in Bothell must not win
        }
        let b = try await f.search(SearchQuery(text: "700 harrison st bothell", focus: seattle, limit: 6)).results.first
        XCTAssertEqual(b?.context, "Bothell 98011")
    }

    // MARK: the bundled place list

    func testTownsNeedNoShards() async throws {
        let f = PlaceFinder(archive: nil)
        for (q, name, state) in [("austin", "Austin", "Texas"), ("austin tx", "Austin", "Texas"), ("Springfield, IL", "Springfield", "Illinois"), ("springfield missouri", "Springfield", "Missouri"),
                                 ("St. Louis", "Saint Louis", "Missouri"), ("new york", "New York", "New York"), ("78701", "78701", "Texas"), ("texas", "Texas", "State")] {
            let r = try await f.search(SearchQuery(text: q, focus: seattle, limit: 6)).results.first
            XCTAssertEqual(r?.name, name, q)
            XCTAssertEqual(r?.context, state, q)
            XCTAssertEqual(r?.kind, .place, q)
        }
        let typed = try await names(f, "phila")
        XCTAssertEqual(typed, ["Philadelphia"])
    }

    /// What a voice trip takes as a town: the big ones by name alone, any with its state, nothing else.
    func testTownNamed() {
        let f = PlaceFinder(archive: nil), nashville = Coordinate(lat: 36.16, lon: -86.78), columbus = Coordinate(lat: 39.96, lon: -83.0)
        XCTAssertEqual(f.town(named: "Memphis", focus: nashville)?.state, "TN")
        XCTAssertEqual(f.town(named: "Cleveland", focus: columbus)?.state, "OH")
        XCTAssertEqual(f.town(named: "Knoxville Tennessee", focus: nil)?.state, "TN")
        XCTAssertNil(f.town(named: "Duke Chapel", focus: nashville))
        XCTAssertNil(f.town(named: "coffee", focus: nashville))
        XCTAssertNil(f.town(named: "Virginia", focus: nashville).flatMap { $0.kind == .state ? $0 : nil })
        XCTAssertNil(f.town(named: "the airport", focus: columbus))
    }

    func testMisspelledTown() async throws {
        let f = finder()
        for (q, name) in [("ralegih", "Raleigh"), ("pittsburg pa", "Pittsburgh"), ("sna antonio", "San Antonio"), ("philadelpia", "Philadelphia")] {
            let r = try await f.search(SearchQuery(text: q, focus: seattle, limit: 6)).results.first
            XCTAssertEqual(r?.name, name, q)
        }
        let named = try await names(f, "Emerald Beans")
        XCTAssertEqual(named.first, "Emerald Beans")
    }

    func testReadings() throws {
        let g = try XCTUnwrap(Gazetteer.bundled)
        func read(_ s: String) -> String? {
            g.parse(SearchIndex.queryWords(s).words, focus: seattle).reading.map { "\($0.what.joined(separator: " "))|\($0.town.label)|\($0.strong)" }
        }
        XCTAssertEqual(read("coffee in austin"), "coffee|Austin, TX|true")
        XCTAssertEqual(read("pizza new york"), "pizza|New York, NY|false")
        XCTAssertEqual(read("museum washington dc"), "museum|Washington, DC|true")
        XCTAssertEqual(read("500 pine st 98101"), "500 pine st|98101|true")
        XCTAssertNil(read("123 main"))
        XCTAssertNil(read("12 n washington"))
        XCTAssertNil(read("space needle"))
        XCTAssertNil(read("nearest gas"))
        XCTAssertEqual(g.nearest(to: seattle)?.state, "WA")
    }

    // MARK: connection and cache

    func testCachedShardsAnswerOffline() async throws {
        let s = Server(pack)
        _ = try await PlaceFinder(archive: archive(s)).search(SearchQuery(text: "space needle", focus: seattle, limit: 6))
        s.lock.withLock { s.offline = true }
        let before = s.reads
        let a = try await PlaceFinder(archive: archive(s)).search(SearchQuery(text: "space needle", focus: seattle, limit: 6))   // a relaunch
        XCTAssertEqual(a.results.first?.name, "Space Needle")
        XCTAssertTrue(a.isComplete)
        XCTAssertEqual(s.reads, before)
    }

    func testWhatWasFoundCloseByIsNotLookedForFartherAway() async throws {
        let a = archive(Server(pack)), f = PlaceFinder(archive: a), eastside = Coordinate(lat: 47.61, lon: -122.23)   // 8.5 km from the next shard
        for _ in 0..<2 {   // the second time too: the area is still not on the phone as a whole
            let r = try await f.search(SearchQuery(text: "emerald beans", focus: eastside, limit: 6))
            XCTAssertEqual(r.results.first?.name, "Emerald Beans")
            XCTAssertTrue(r.isComplete)
        }
        XCTAssertEqual(a.stats.network, 2)   // the manifest and one of the two shards within 25 km
        let far = try await f.search(SearchQuery(text: "space needle", focus: eastside, limit: 6))   // only in the other one
        XCTAssertEqual(far.results.first?.name, "Space Needle")
        XCTAssertEqual(a.stats.network, 3)
    }

    func testOfflineWithoutShardsStillGivesTheTownAndSaysSo() async throws {
        let s = Server(pack)
        let a = archive(s)
        try await a.manifest()
        s.lock.withLock { s.offline = true }
        let r = try await PlaceFinder(archive: a).search(SearchQuery(text: "coffee in austin", focus: seattle, limit: 6))
        XCTAssertEqual(r.results.map(\.name), ["Austin"])
        XCTAssertFalse(r.isComplete)
    }

    func testMissingSearchDataIsNotCalledOffline() async throws {
        let gone = Server(pack.appending(path: "nowhere")), off = Server(pack)   // the server has no such file; there is no connection
        off.offline = true
        let a = try await PlaceFinder(archive: archive(gone)).search(SearchQuery(text: "coffee in austin", focus: seattle, limit: 6))
        XCTAssertEqual(a.results.first?.name, "Austin")
        XCTAssertTrue(a.isLayerMissing)
        let b = try await PlaceFinder(archive: archive(off)).search(SearchQuery(text: "coffee in austin", focus: seattle, limit: 6))
        XCTAssertEqual(b.results.first?.name, "Austin")
        XCTAssertFalse(b.isLayerMissing)
        XCTAssertFalse(b.isComplete)
    }

    func testWhatIsOnThePhoneComesFirst() async throws {
        final class Box: @unchecked Sendable { var got: [PlaceFinder.Answer] = [] }
        let box = Box()
        let a = try await finder().search(SearchQuery(text: "austin", focus: seattle, limit: 6)) { box.got.append($0) }
        XCTAssertEqual(box.got.first?.results.first?.name, "Austin")
        XCTAssertEqual(box.got.first?.isComplete, false)
        XCTAssertTrue(a.isComplete)
    }

    func testSavedAreaSurvivesClearingTheCache() async throws {
        let s = Server(pack), pins = dir.appending(path: "pins")
        func make() -> (ShardArchive, TileDiskCache) {
            let c = TileDiskCache(directory: dir.appending(path: "lru"), pinnedDirectory: pins)
            return (ShardArchive(version: "v1", cache: c) { Server.Source(server: s, name: $0) }, c)
        }
        let (a, c) = make()
        try await a.manifest()
        let keys = a.shards(minLat: 47.4, minLon: -122.5, maxLat: 47.8, maxLon: -122.1).map(\.key)
        XCTAssertEqual(keys.count, 2)
        try await a.pin(keys)
        c.clear()
        s.lock.withLock { s.offline = true }
        let r = try await PlaceFinder(archive: make().0).search(SearchQuery(text: "space needle", focus: seattle, limit: 6))
        XCTAssertEqual(r.results.first?.name, "Space Needle")
    }

    func testDamagedShardIsNotKept() async throws {
        let s = Server(pack), a = archive(s)
        s.corrupt = true
        try await a.manifest()
        let k = try XCTUnwrap(a.keys(lat: seattle.lat, lon: seattle.lon, km: 1).first)
        do { _ = try await a.file(k); XCTFail("a damaged shard was accepted") } catch {}
        XCTAssertNil(a.cached(k))
        s.lock.withLock { s.corrupt = false }
        _ = try await a.file(k)
        XCTAssertNotNil(a.cached(k))
    }

    // MARK: address layers

    func layers(_ s: Server, off: Set<String> = []) -> AddressLayers {
        AddressLayers(version: "a1", cache: TileDiskCache(directory: dir.appending(path: "a")), off: off) { Server.Source(server: s, name: "addresses/" + $0) }
    }

    func testAddressLayersAnswerNextToTheShards() async throws {
        let f = PlaceFinder(archive: archive(Server(pack)), addresses: layers(Server(pack)))
        let r = try await f.search(SearchQuery(text: "2100 barton springs rd austin tx", focus: seattle, limit: 6)).results
        XCTAssertEqual(r.first?.name, "2100 Barton Springs Road")
        XCTAssertEqual(r.first?.attribution, "Addresses: tx-two")
        // a door both sources have is listed once
        let both = try await f.search(SearchQuery(text: "1100 congress ave austin", focus: seattle, limit: 6)).results.filter { $0.kind == .address }
        XCTAssertEqual(both.count, 1)
        // places still come from the search set, without a credit of an address source
        let coffee = try await f.search(SearchQuery(text: "coffee in austin", focus: seattle, limit: 6)).results
        XCTAssertEqual(coffee.filter { $0.category == "coffee" }.count, 3)
        XCTAssertNil(coffee.first?.attribution)
        let at = try await f.address(at: Coordinate(lat: 30.26401, lon: -97.77001))
        XCTAssertEqual(at?.attribution, "Addresses: tx-two")
    }

    func testOneSourceOff() async throws {
        let f = PlaceFinder(archive: archive(Server(pack)), addresses: layers(Server(pack), off: ["tx-two"]))
        let gone = try await f.search(SearchQuery(text: "2100 barton springs rd austin tx", focus: seattle, limit: 6)).results
        XCTAssertFalse(gone.contains { $0.kind == .address })
        let kept = try await f.search(SearchQuery(text: "1200 congress ave austin tx", focus: seattle, limit: 6)).results
        XCTAssertEqual(kept.first?.attribution, "Addresses: tx-one")
    }

    func testSearchGoesOnWithoutTheLayers() async throws {
        let s = Server(pack)
        s.offline = true
        let a = try await PlaceFinder(archive: archive(Server(pack)), addresses: layers(s)).search(SearchQuery(text: "500 pine st", focus: seattle, limit: 6))
        XCTAssertEqual(a.results.first?.name, "500 Pine Street")
        XCTAssertTrue(a.isComplete)
    }

    func testEveryAddressSourceIsCredited() {
        XCTAssertGreaterThan(AddressSource.all.count, 60)
        for s in AddressSource.all {
            XCTAssertTrue(s.credit.hasPrefix("Addresses: "), s.id)
            XCTAssertNotNil(URL(string: s.link), s.id)
        }
        let ids = Set(AddressSource.all.map(\.id))
        for out in ["us/fl/hillsborough", "us/fl/manatee", "us/id/ada", "us/mi/muskegon", "us/co/statewide"] { XCTAssertFalse(ids.contains(out), out) }
    }

    // MARK: installed region, indexes for other callers, reverse lookup

    func testInstalledRegionIsUsedWithoutFetching() async throws {
        let a = archive(Server(pack))
        try await a.manifest()
        let file = try await a.file(try XCTUnwrap(a.keys(lat: 47.6206, lon: -122.3493, km: 0).first))
        let copy = dir.appending(path: "washington.search.sqlite")
        try FileManager.default.copyItem(at: file, to: copy)
        let s = Server(pack)
        s.offline = true
        let f = PlaceFinder(archive: ShardArchive(version: "v2", cache: TileDiskCache(directory: dir.appending(path: "empty"))) { Server.Source(server: s, name: $0) }, landmarks: nil)   // the bundled places need no search data
        await f.setInstalled(path: copy.path)
        let r = try await f.search(SearchQuery(text: "space needle", focus: seattle, limit: 6))
        XCTAssertEqual(r.results.first?.name, "Space Needle")
        XCTAssertTrue(r.isComplete)
        await f.setInstalled(path: nil)
        let none = try await names(f, "space needle")
        XCTAssertEqual(none, [])
    }

    func testIndexAroundPoints() async throws {
        let f = finder()
        let i = try await f.index(around: [seattle, Coordinate(lat: 30.2711, lon: -97.7437)], km: 25)
        XCTAssertEqual(i.parts.count, 4)   // two tiles around each city
        XCTAssertEqual(try i.search(SearchQuery(text: "coffee", limit: 10)).results.count, 5)
        XCTAssertEqual(f.places(in: ["costco austin tx", "Seattle", "gas"], focus: seattle).count, 2)
    }

    func testAddressAtAPoint() async throws {
        let f = finder()
        let r = try await f.address(at: Coordinate(lat: 47.61215, lon: -122.33585))
        XCTAssertEqual(r?.name, "510 Pine Street")
        XCTAssertEqual(r?.context, "Seattle 98101")
        let sea = try await f.address(at: Coordinate(lat: 47.63, lon: -122.45))
        XCTAssertNil(sea)
    }
}

/// NAV-21 (US-18, US-19): the words for a dropped pin and a tapped place, from the same shards as search.
extension PlaceFinderTests {
    func testDescribeAndPlaceAt() async throws {
        let t = self
        let f = finder()
        // a door within 150 m: "510 Pine Street, Seattle WA"
        let d = await f.describe(at: Coordinate(lat: 47.61215, lon: -122.33585))
        XCTAssertEqual(d.door, "510 Pine Street")
        XCTAssertEqual(d.town, "Seattle"); XCTAssertEqual(d.postcode, "98101"); XCTAssertEqual(d.state, "WA")
        XCTAssertEqual(d.line(), "510 Pine Street, Seattle WA")
        // no door in the water: the town and state still come from the place list, and a street from the road graph can stand in
        let sea = await f.describe(at: Coordinate(lat: 47.63, lon: -122.45))
        XCTAssertNil(sea.door); XCTAssertNil(sea.line())
        XCTAssertEqual(sea.line(street: "Main Street"), "Main Street, \(sea.town ?? "") \(sea.state ?? "")")
        // a named place under a point: take one from a search, then ask from 10 m away
        let hit = try await f.search(SearchQuery(text: "coffee", focus: t.seattle, limit: 6)).results.first { $0.kind == .poi }
        let poi = try XCTUnwrap(hit)
        let near = Coordinate(lat: poi.location.lat + 0.00009, lon: poi.location.lon)
        let p = try await f.place(at: near, withinM: 40)
        XCTAssertNotNil(p)
        XCTAssertLessThan(p?.result.distanceM ?? 999, 40)
        XCTAssertFalse(p?.result.name.isEmpty ?? true)
        let none = try await f.place(at: Coordinate(lat: 47.63, lon: -122.45), withinM: 40)
        XCTAssertNil(none)
    }

    func testCategoryLabels() {
        XCTAssertEqual(SearchIndex.categoryLabel(PoiTags(amenity: "fuel"), detail: "fuel"), "Gas station")
        XCTAssertEqual(SearchIndex.categoryLabel(PoiTags(), detail: "stadium"), "Stadium")
        XCTAssertEqual(SearchIndex.categoryLabel(PoiTags(amenity: "atm"), detail: "atm"), "ATM")
        XCTAssertEqual(SearchIndex.categoryLabel(PoiTags(), detail: "leisure=pitch"), "Pitch")
        XCTAssertNil(SearchIndex.categoryLabel(PoiTags(), detail: ""))
    }
}
