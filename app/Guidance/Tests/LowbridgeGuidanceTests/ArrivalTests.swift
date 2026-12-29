import XCTest
@testable import LowbridgeGuidance

final class ArrivalSideTests: XCTestCase {
    static let o = GeoPoint(latitude: 36.0, longitude: -79.0)
    static let mLat = 1 / 111_195.0, mLon = 1 / (111_195.0 * cos(36.0 * .pi / 180))

    /// A straight road of `n` points 10 m apart ending at `o`, heading `deg` (0 north, 90 east); and a point `ahead` m ahead of the end and `left` m to its left.
    func road(_ deg: Double, ahead: Double = 0, left: Double = 0, points n: Int = 8) -> (line: [GeoPoint], dest: GeoPoint) {
        let (ux, uy) = (sin(deg * .pi / 180), cos(deg * .pi / 180))  // east, north
        func at(_ along: Double, _ lat: Double) -> GeoPoint {
            let e = ux * along - uy * lat, nn = uy * along + ux * lat  // left of (ux, uy) is (-uy, ux)
            return GeoPoint(latitude: Self.o.latitude + nn * Self.mLat, longitude: Self.o.longitude + e * Self.mLon)
        }
        return ((0..<n).map { at(-Double(n - 1 - $0) * 10, 0) }, at(ahead, left))
    }

    func side(_ deg: Double, ahead: Double = 0, left: Double) -> StreetSide? {
        let r = road(deg, ahead: ahead, left: left)
        return ArrivalSide.side(route: r.line, destination: r.dest)?.side
    }

    func testRightAndLeftInAllFourHeadings() {
        for deg in [0.0, 90, 180, 270, 37, 215] {
            XCTAssertEqual(side(deg, left: -15), .right, "heading \(deg)")
            XCTAssertEqual(side(deg, left: 15), .left, "heading \(deg)")
        }
    }

    func testNorthboundEastIsRight() {  // the sanity check against a map: driving north, a house to the east is on the right
        let line = [GeoPoint(latitude: 35.9990, longitude: -79.0), GeoPoint(latitude: 36.0, longitude: -79.0)]
        let east = GeoPoint(latitude: 36.0, longitude: -79.0 + 20 * Self.mLon)
        XCTAssertEqual(ArrivalSide.side(route: line, destination: east)?.side, .right)
        let west = GeoPoint(latitude: 36.0, longitude: -79.0 - 20 * Self.mLon)
        XCTAssertEqual(ArrivalSide.side(route: line, destination: west)?.side, .left)
    }

    func testMeasuredLateralOffset() {
        let r = road(90, left: 14)
        let reading = ArrivalSide.side(route: r.line, destination: r.dest)!
        XCTAssertEqual(reading.lateral_m, 14, accuracy: 0.05)
        XCTAssertEqual(reading.along_m, 0, accuracy: 0.05)
    }

    func testOnTheRoadSaysNothing() {
        XCTAssertNil(side(0, left: 3))
        XCTAssertNil(side(0, left: -4.9))
        XCTAssertNotNil(side(0, left: -6.5))
    }

    func testMostlyAheadSaysNothing() {  // the pin is beyond the end of the road: ahead, not beside
        XCTAssertNil(side(0, ahead: 60, left: 10))
        XCTAssertEqual(side(0, ahead: 8, left: 10), .left)  // beside and a little ahead is still a side
    }

    func testFarFromTheRoadSaysNothing() {
        XCTAssertNil(side(0, left: 400))
    }

    func testDegenerateRoutes() {
        XCTAssertNil(ArrivalSide.side(route: [], destination: Self.o))
        XCTAssertNil(ArrivalSide.side(route: [Self.o], destination: Self.o))
        XCTAssertNil(ArrivalSide.side(route: [Self.o, Self.o], destination: GeoPoint(latitude: 36.0001, longitude: -79.0)))  // a zero-length tail has no direction
    }

    func testZeroLengthTailIsSkipped() {  // duplicate end points: the direction comes from the last distinct stretch
        var r = road(0, left: -15)
        r.line.append(r.line.last!)
        XCTAssertEqual(ArrivalSide.side(route: r.line, destination: r.dest)?.side, .right)
    }

    func testShortRouteUsesWhatThereIs() {
        let r = road(180, left: 20, points: 2)  // 10 m of road, heading south: left is east
        XCTAssertEqual(ArrivalSide.side(route: r.line, destination: r.dest)?.side, .left)
    }

    func testTheRoadBendsAtTheEnd() {  // the last 15 m decide, not the road before the bend
        let o = Self.o
        let eastward = (0..<6).map { GeoPoint(latitude: o.latitude, longitude: o.longitude - Double(60 - $0 * 10) * Self.mLon) }
        let tail = [GeoPoint(latitude: o.latitude + 10 * Self.mLat, longitude: o.longitude), GeoPoint(latitude: o.latitude + 20 * Self.mLat, longitude: o.longitude)]
        let dest = GeoPoint(latitude: o.latitude + 20 * Self.mLat, longitude: o.longitude + 15 * Self.mLon)  // heading north at the end: east is right
        XCTAssertEqual(ArrivalSide.side(route: eastward + tail, destination: dest)?.side, .right)
    }

    func testSpokenAppendsTheSideOnce() {
        XCTAssertEqual(ArrivalSide.spoken(instruction: "You have arrived", side: .right), "You have arrived. Your destination is on the right")
        XCTAssertEqual(ArrivalSide.spoken(instruction: "You have arrived", side: nil), "You have arrived")
    }
}

final class ParkingRankerTests: XCTestCase {
    let dest = GeoPoint(latitude: 36.0, longitude: -79.0)
    func lot(_ id: Int, _ name: String, east m: Double, north: Double = 0) -> ParkingCandidate {
        ParkingCandidate(id: id, name: name, location: GeoPoint(latitude: 36.0 + north / 111_195, longitude: -79.0 + m / (111_195 * cos(36 * .pi / 180))))
    }

    func testNearestFirstWithinWalkingRange() {
        let o = ParkingRanker.rank([lot(1, "Far Deck", east: 900), lot(2, "City Deck", east: 250), lot(3, "Corner Lot", east: 90), lot(4, "Lot B", east: 500)], near: dest)
        XCTAssertEqual(o.map(\.name), ["Corner Lot", "City Deck", "Lot B"])
        XCTAssertEqual(o[0].distance_m, 90, accuracy: 1)
    }

    func testLimitAndUnnamed() {
        let o = ParkingRanker.rank((1...6).map { lot($0, $0 == 1 ? "  " : "Lot \($0)", east: Double($0) * 50) }, near: dest)
        XCTAssertEqual(o.count, 3)
        XCTAssertEqual(o[0].name, "Parking")
    }

    func testOneLotMappedTwiceIsOne() {
        let o = ParkingRanker.rank([lot(1, "Main Deck", east: 100), lot(2, "Main Deck", east: 120), lot(3, "Main Deck", east: 400)], near: dest)
        XCTAssertEqual(o.map(\.id), [1, 3])  // 20 m apart is the same lot; 300 m apart is another
    }

    func testLotsWithNoNameAreToldApartByWhatTheMapKnows() {
        var deck = lot(1, "Parking", east: 80)
        deck.what = "Parking deck"
        let ranked = ParkingRanker.rank([deck, lot(2, "Parking", east: 0, north: 200), lot(3, "City Lot", east: 300)], near: dest)
        XCTAssertEqual(ranked.map(\.name), ["Parking deck", "Parking", "City Lot"])
        XCTAssertEqual(ranked.map(\.unnamed), [true, true, false])
        let o = ParkingRanker.described(ranked, byStreet: ["Oak Street", "", "Elm Street"], from: dest)
        XCTAssertEqual(o.map(\.name), ["Parking deck by Oak Street", "Parking", "City Lot"])  // a named lot keeps its name
        XCTAssertEqual(o.map(\.side), ["", "", ""])
        XCTAssertEqual(o[0].distanceText, "260 ft away")
    }

    func testTwoThatWouldReadTheSameSayWhichWayTheyAre() {
        let ranked = ParkingRanker.rank([lot(1, "Parking", east: 100), lot(2, "Parking", east: -150), lot(3, "Parking", east: 0, north: -200)], near: dest)
        let o = ParkingRanker.described(ranked, byStreet: ["Oak Street", "Oak Street", ""], from: dest)
        XCTAssertEqual(o.map(\.name), ["Parking by Oak Street", "Parking by Oak Street", "Parking"])
        XCTAssertEqual(o.map(\.side), ["east", "west", ""])
        XCTAssertEqual(o[1].distanceText, "490 ft west")
        XCTAssertEqual(ParkingRanker.described(ranked, byStreet: [], from: dest).map(\.side), ["east", "west", "south"])  // no street data
    }

    func testAnEntranceAndItsDeckAreOneDeck() {
        var deck = lot(2, "Parking", east: 120)
        deck.what = "Parking deck"
        deck.note = "Paid"
        let o = ParkingRanker.rank([lot(1, "Parking", east: 100), deck], near: dest)
        XCTAssertEqual(o.map(\.name), ["Parking deck"])
        XCTAssertEqual(o[0].note, "Paid")
    }

    func testThreeStates() {
        XCTAssertEqual(ParkingRanker.result([lot(1, "Lot", east: 100)], near: dest, hasData: true), .options(ParkingRanker.rank([lot(1, "Lot", east: 100)], near: dest)))
        XCTAssertEqual(ParkingRanker.result([lot(1, "Far", east: 3000)], near: dest, hasData: true), .noneNearby(radius_m: 600))  // the finder widens its search: a far one is no answer
        XCTAssertEqual(ParkingRanker.result([], near: dest, hasData: false), .noData)
        XCTAssertEqual(ParkingRanker.result([], near: dest, hasData: true), .noneNearby(radius_m: 600))
    }

    func testLabels() {
        XCTAssertEqual(ParkingRanker.label(90), "300 ft")
        XCTAssertEqual(ParkingRanker.label(500), "0.3 mi")
        XCTAssertEqual(ParkingRanker.label(90, metric: true), "90 m")
    }
}

final class TripOdometerTests: XCTestCase {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    func p(_ north: Double) -> GeoPoint { GeoPoint(latitude: 36.0 + north / 111_195, longitude: -79.0) }

    func testSumsHopsAndTime() {
        var o = TripOdometer(); o.begin(at: t0)
        for i in 0...10 { o.add(p(Double(i) * 100), accuracy_m: 5, at: t0.addingTimeInterval(Double(i) * 10)) }
        XCTAssertEqual(o.distance_m, 1000, accuracy: 2)
        let s = o.summary(arrivedAt: t0.addingTimeInterval(120))!
        XCTAssertEqual(s.duration_s, 120)
    }

    func testJitterJumpsAndBadFixesAreNotDriving() {
        var o = TripOdometer(); o.begin(at: t0)
        o.add(p(0), accuracy_m: 5, at: t0)
        for i in 1...50 { o.add(p(Double(i % 2) * 2), accuracy_m: 5, at: t0.addingTimeInterval(Double(i))) }  // a standing car wobbling 2 m
        XCTAssertEqual(o.distance_m, 0)
        o.add(p(50_000), accuracy_m: 5, at: t0.addingTimeInterval(60))  // 50 km in 10 s
        XCTAssertEqual(o.distance_m, 0)
        o.add(p(200), accuracy_m: 500, at: t0.addingTimeInterval(70))   // a fix that knows nothing
        XCTAssertEqual(o.distance_m, 0)
    }

    func testSlowCreepAddsUp() {
        var o = TripOdometer(); o.begin(at: t0)
        for i in 0...20 { o.add(p(Double(i) * 2), accuracy_m: 5, at: t0.addingTimeInterval(Double(i) * 2)) }  // 2 m a step: each hop alone is jitter
        XCTAssertEqual(o.distance_m, 40, accuracy: 6)
    }

    func testNothingBeforeBeginAndAfterReset() {
        var o = TripOdometer()
        o.add(p(0), accuracy_m: 5, at: t0); o.add(p(100), accuracy_m: 5, at: t0.addingTimeInterval(10))
        XCTAssertEqual(o.distance_m, 0)
        XCTAssertNil(o.summary(arrivedAt: t0))
        o.begin(at: t0); o.reset()
        XCTAssertNil(o.startedAt)
    }
}

final class ParkedSpotTests: XCTestCase {
    func store() -> ParkedSpotStore {
        ParkedSpotStore(url: FileManager.default.temporaryDirectory.appending(path: "nav24-\(UUID().uuidString)/parked-car.json"))
    }

    func testRoundTripAndClear() {
        let s = store(), when = Date(timeIntervalSinceReferenceDate: 5000)
        XCTAssertNil(s.load())
        s.save(ParkedSpot(point: GeoPoint(latitude: 36.1, longitude: -79.1), savedAt: when, note: "Ballpark"))
        XCTAssertEqual(s.load(), ParkedSpot(point: GeoPoint(latitude: 36.1, longitude: -79.1), savedAt: when, note: "Ballpark"))
        s.save(ParkedSpot(point: GeoPoint(latitude: 36.2, longitude: -79.2), savedAt: when, note: ""))  // one spot: the newer replaces
        XCTAssertEqual(s.load()?.latitude, 36.2)
        #if canImport(Darwin)  // Linux has no backup flag
        let backup = try? s.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(backup, true)  // like the saved places: not copied off the device
        #endif
        s.clear()
        XCTAssertNil(s.load())
        s.clear()  // nothing there: no trouble
    }

    func testAge() {
        let t = Date(timeIntervalSinceReferenceDate: 0), spot = ParkedSpot(point: GeoPoint(latitude: 0, longitude: 0), savedAt: t, note: "")
        XCTAssertEqual(spot.age(now: t.addingTimeInterval(30)), "Parked just now")
        XCTAssertEqual(spot.age(now: t.addingTimeInterval(12 * 60)), "Parked 12 min ago")
        XCTAssertEqual(spot.age(now: t.addingTimeInterval(3 * 3600)), "Parked 3 h ago")
        XCTAssertEqual(spot.age(now: t.addingTimeInterval(30 * 3600)), "Parked yesterday")
        XCTAssertEqual(spot.age(now: t.addingTimeInterval(4 * 86400)), "Parked 4 days ago")
    }
}

final class ArrivalLatchTests: XCTestCase {
    func testOneBadFixDoesNotLatch() {
        var l = ArrivalLatch()
        XCTAssertFalse(l.latches(arrived: true, accuracy_m: 40))   // a dead-reckoned estimate or a canyon fix
        XCTAssertFalse(l.latches(arrived: false, accuracy_m: 5))   // the car is not there after all
        XCTAssertFalse(l.latches(arrived: true, accuracy_m: 40))   // the streak was broken: again one
    }

    func testInvalidOrVeryBadAccuracyNeverLatches() {
        var l = ArrivalLatch()
        for _ in 0..<5 { XCTAssertFalse(l.latches(arrived: true, accuracy_m: -1)) }
        for _ in 0..<5 { XCTAssertFalse(l.latches(arrived: true, accuracy_m: 100)) }
    }

    func testTwoGoodFixesLatch() {
        var l = ArrivalLatch()
        XCTAssertTrue(l.latches(arrived: true, accuracy_m: 5))
        XCTAssertTrue(l.latches(arrived: true, accuracy_m: 5))
    }

    func testAGoodFixAfterABadOneLatches() {
        var l = ArrivalLatch()
        XCTAssertFalse(l.latches(arrived: true, accuracy_m: 50))
        XCTAssertTrue(l.latches(arrived: true, accuracy_m: 8))
    }

    func testTwoConsecutiveMediocreFixesLatch() {
        var l = ArrivalLatch()
        XCTAssertFalse(l.latches(arrived: true, accuracy_m: 40))
        XCTAssertTrue(l.latches(arrived: true, accuracy_m: 40))
    }

    func testBoundaryAndReset() {
        var l = ArrivalLatch()
        XCTAssertTrue(l.latches(arrived: true, accuracy_m: 25))
        XCTAssertFalse(l.latches(arrived: true, accuracy_m: 25.1))
        l.reset()
        XCTAssertFalse(l.latches(arrived: true, accuracy_m: 65))
        XCTAssertTrue(l.latches(arrived: true, accuracy_m: 65))
    }

    /// Routing.swift passes accuracy -1 while the position is only estimated (dead reckoning): arrived fixes then never latch, however many come,
    /// and they reset a streak a real mediocre fix had started; the first real fix near the end latches.
    func testAccuracyFedToTheLatchIsMinusOneWhenEstimated() {
        XCTAssertEqual(ArrivalLatch.accuracy(approximate: true, horizontalAccuracy: 5), -1)
        XCTAssertEqual(ArrivalLatch.accuracy(approximate: false, horizontalAccuracy: 5), 5)
        var l = ArrivalLatch()
        XCTAssertFalse(l.latches(arrived: true, accuracy_m: ArrivalLatch.accuracy(approximate: true, horizontalAccuracy: 5)))
        XCTAssertTrue(l.latches(arrived: true, accuracy_m: ArrivalLatch.accuracy(approximate: false, horizontalAccuracy: 5)))
    }

    func testEstimatedPositionNeverLatchesAndARealFixThenDoes() {
        var l = ArrivalLatch()
        for _ in 0..<10 { XCTAssertFalse(l.latches(arrived: true, accuracy_m: -1)) }
        XCTAssertTrue(l.latches(arrived: true, accuracy_m: 5))
        var m = ArrivalLatch()
        XCTAssertFalse(m.latches(arrived: true, accuracy_m: 40))   // first mediocre real fix
        XCTAssertFalse(m.latches(arrived: true, accuracy_m: -1))   // an estimate in between resets the streak
        XCTAssertFalse(m.latches(arrived: true, accuracy_m: 40))   // so this is the first again
        XCTAssertTrue(m.latches(arrived: true, accuracy_m: 40))
    }
}
