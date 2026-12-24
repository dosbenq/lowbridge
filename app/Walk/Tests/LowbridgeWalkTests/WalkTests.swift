import Foundation
import XCTest
@testable import LowbridgeWalk

/// A made-up neighbourhood, drawn in metres east and north of a corner in Durham and written as walking tiles.
private struct Town {
    static let origin = WalkPoint(lat: 35.9940, lon: -78.8990)
    var nodes: [(x: Double, y: Double, bits: NodeBits)] = []
    var ways: [(kind: WayKind, bits: UInt16, name: String, nodes: [Int])] = []

    static func point(_ x: Double, _ y: Double) -> WalkPoint {
        WalkPoint(lat: origin.lat + y / 111_320, lon: origin.lon + x / (111_320 * cos(origin.lat * .pi / 180)))
    }

    mutating func node(_ x: Double, _ y: Double, _ bits: NodeBits = []) -> Int {
        nodes.append((x, y, bits))
        return nodes.count - 1
    }

    mutating func way(_ kind: WayKind, _ name: String = "", _ ids: [Int], bits: UInt16 = 0) {
        ways.append((kind, bits, name, ids))
    }

    func tile() -> Data {
        var out = Data("LBWK".utf8) + Data([1])
        func put(_ v: UInt64) {
            var v = v
            while v >= 0x80 { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
            out.append(UInt8(v))
        }
        func deltas(_ values: [Int64]) {
            var last: Int64 = 0
            for v in values { let d = v - last; last = v; put(UInt64(bitPattern: (d << 1) ^ (d >> 63))) }
        }
        let names = [""] + ways.map(\.name).filter { !$0.isEmpty }
        put(UInt64(names.count))
        names.forEach { put(UInt64($0.utf8.count)) }
        names.forEach { out.append(contentsOf: Array($0.utf8)) }
        put(UInt64(nodes.count))
        deltas(nodes.indices.map { Int64($0 + 100) })
        deltas(nodes.map { Int64((Self.point($0.x, $0.y).lat * 1e6).rounded()) })
        deltas(nodes.map { Int64((Self.point($0.x, $0.y).lon * 1e6).rounded()) })
        out.append(contentsOf: nodes.map(\.bits.rawValue))
        put(UInt64(ways.count))
        deltas(ways.indices.map { Int64($0 + 1) })
        out.append(contentsOf: ways.map(\.kind.rawValue))
        ways.forEach { put(UInt64($0.bits)) }
        ways.forEach { put(UInt64($0.name.isEmpty ? 0 : names.firstIndex(of: $0.name)!)) }
        ways.forEach { put(UInt64($0.nodes.count)) }
        deltas(ways.flatMap { $0.nodes.map(Int64.init) })
        return out
    }

    /// Served for whichever tile the town's corner is in.
    struct Source: WalkTileSource {
        let data: Data
        func tile(_ id: TileID) async throws -> Data? { id == WalkTile.tile(of: Town.origin) ? data : nil }
    }

    var router: WalkRouter { WalkRouter(source: Source(data: tile())) }

    func route(_ a: (Double, Double), _ b: (Double, Double)) async throws -> WalkRoute {
        try await router.route(from: Self.point(a.0, a.1), to: Self.point(b.0, b.1))
    }
}

private let sidewalkYes: UInt16 = 1, sidewalkNo: UInt16 = 2, unlitBit: UInt16 = 1 << 4

final class WalkTests: XCTestCase {
    /// Oak Street runs north to a junction with Main Street (secondary) running east to west; the walk goes on north.
    private func crossroads(junction: NodeBits = [], mainSidewalk: UInt16 = sidewalkYes) -> Town {
        var t = Town()
        let s = t.node(0, -100), j = t.node(0, 0, junction), n = t.node(0, 100), w = t.node(-150, 0), e = t.node(150, 0)
        t.way(.residential, "Oak Street", [s, j, n], bits: sidewalkYes)
        t.way(.secondary, "Main Street", [w, j, e], bits: mainSidewalk)
        return t
    }

    func testStraightAcrossAStreetIsACrossing() async throws {
        let r = try await crossroads().route((0, -90), (0, 90))
        XCTAssertEqual(r.distance_m, 180, accuracy: 2)
        XCTAssertEqual(r.steps.map(\.instruction), ["Head north on Oak Street", "Cross Main Street", "Arrive at your destination"])
        XCTAssertEqual(r.crossings, 1)
        XCTAssertEqual(r.steps[1].at_m, 90, accuracy: 2)
        XCTAssertEqual(r.notes.filter { $0.kind == .crossing }.map(\.text),
                       ["The map shows no crosswalk or signal here. Look for one, and check traffic both ways before you step out."])
    }

    func testSignalAndCrosswalkAreSaidAndNeedNoWarning() async throws {
        let signal = try await crossroads(junction: .signals).route((0, -90), (0, 90))
        XCTAssertEqual(signal.steps[1].kind, .cross(.signals))
        XCTAssertEqual(signal.steps[1].instruction, "Cross Main Street at the signal")
        XCTAssertTrue(signal.notes.isEmpty)
        let marked = try await crossroads(junction: [.crossing, .marked]).route((0, -90), (0, 90))
        XCTAssertEqual(marked.steps[1].instruction, "Cross Main Street at the crosswalk")
    }

    func testTurningAtAJunctionWithoutLeavingTheSideIsNoCrossing() async throws {
        let r = try await crossroads().route((0, -90), (100, 0))
        XCTAssertEqual(r.crossings, 0)
        XCTAssertEqual(r.steps.map(\.instruction), ["Head north on Oak Street", "Turn right onto Main Street", "Arrive at your destination"])
    }

    func testAMajorStreetWithoutASidewalkIsSaidWithWhatToDo() async throws {
        let r = try await crossroads(mainSidewalk: sidewalkNo).route((0, -90), (100, 0))
        let note = try XCTUnwrap(r.notes.first { $0.kind == .noSidewalk })
        XCTAssertEqual(note.text, "The map shows no sidewalk on Main Street for 330 ft. Look for one. If there is none, keep to the left, facing traffic.")
        let unknown = try await crossroads(mainSidewalk: 0).route((0, -90), (100, 0))
        XCTAssertEqual(unknown.notes.map(\.kind), [.unknownSidewalk])
    }

    func testNoTextSaysSafe() async throws {
        for junction: NodeBits in [[], .signals, [.crossing, .unmarked]] {
            let r = try await crossroads(junction: junction, mainSidewalk: 0).route((0, -90), (100, 40))
            for text in r.steps.map(\.instruction) + r.notes.map(\.text) { XCTAssertFalse(text.lowercased().contains("safe"), text) }
        }
    }

    func testAFootpathBeatsASlightlyShorterStreetWithNoSidewalk() async throws {
        var t = Town()
        let a = t.node(0, 0), b = t.node(200, 0), c = t.node(0, 30), d = t.node(200, 30)
        t.way(.secondary, "Bypass", [a, b])
        t.way(.footway, "", [a, c])
        t.way(.footway, "", [c, d])
        t.way(.footway, "", [d, b])
        let r = try await t.route((0, 0), (200, 0))
        XCTAssertEqual(r.distance_m, 260, accuracy: 3)
        XCTAssertTrue(r.notes.isEmpty)
    }

    func testStairsUnlitAndDestinationSide() async throws {
        var t = Town()
        let a = t.node(0, 0), b = t.node(0, 50), c = t.node(0, 60), d = t.node(0, 150)
        t.way(.footway, "Campus Walk", [a, b], bits: unlitBit)
        t.way(.steps, "", [b, c])
        t.way(.footway, "Campus Walk", [c, d], bits: unlitBit)
        let r = try await t.route((0, 0), (20, 140))
        XCTAssertTrue(r.hasStairs)
        XCTAssertEqual(r.steps.map(\.instruction),
                       ["Head north on Campus Walk", "Take the stairs", "Arrive at your destination, on your right"])
        XCTAssertEqual(Set(r.notes.map(\.kind)), [.stairs, .unlit])
    }

    func testAWalkThatBeginsOnStairsSaysSo() async throws {
        var t = Town()
        let a = t.node(0, 0), b = t.node(0, 30), c = t.node(0, 90)
        t.way(.steps, "", [a, b])
        t.way(.footway, "", [b, c])
        let r = try await t.route((0, 0), (0, 90))
        XCTAssertEqual(r.steps.first?.instruction, "Take the stairs, heading north")
    }

    func testBlockedGateIsNotWalkedThrough() async throws {
        var t = Town()
        let a = t.node(0, 0), gate = t.node(0, 50, .blocked), b = t.node(0, 100), c = t.node(60, 0), d = t.node(60, 100)
        t.way(.footway, "", [a, gate, b])
        t.way(.footway, "", [a, c, d, b])
        let r = try await t.route((0, 0), (0, 100))
        XCTAssertEqual(r.distance_m, 220, accuracy: 3)
    }

    func testAnIslandPathNextToTheStartDoesNotStrandTheWalk() async throws {
        var t = Town()
        let a = t.node(0, 0), b = t.node(0, 200), x = t.node(5, -5), y = t.node(5, 5)
        t.way(.residential, "Elm Street", [a, b], bits: sidewalkYes)
        t.way(.footway, "", [x, y])
        let r = try await t.route((6, 0), (0, 190))
        XCTAssertEqual(r.distance_m, 190, accuracy: 3)
    }

    func testFailuresSayWhy() async throws {
        let t = crossroads()
        do { _ = try await t.route((0, 0), (20_000, 0)); XCTFail() } catch WalkError.tooFar {}
        do { _ = try await t.route((0, -90), (0, 900)); XCTFail() } catch { XCTAssertEqual(error as? WalkError, .nothingNear(start: false)) }
        let empty = WalkRouter(source: FolderTileSource(root: URL(fileURLWithPath: "/nonexistent")))
        do { _ = try await empty.route(from: Town.origin, to: Town.point(0, 100)); XCTFail() } catch { XCTAssertEqual(error as? WalkError, .noData) }
    }

    func testDamagedTilesThrowAndDoNotCrash() throws {
        let good = crossroads().tile()
        XCTAssertNoThrow(try WalkTile(good))
        for n in 0..<good.count { XCTAssertThrowsError(try WalkTile(good.prefix(n)), "cut at \(n)") }
        XCTAssertThrowsError(try WalkTile(Data("LBWK".utf8) + Data([9])))
    }

    func testAWalkGoesRoundToASignalRatherThanAcrossABigRoadWithNothing() async throws {
        var t = Town()
        let s = t.node(0, -50), j = t.node(0, 0), n = t.node(0, 50)                        // straight over, nothing mapped
        let s2 = t.node(120, -50), x = t.node(120, 0, .signals), n2 = t.node(120, 50)      // round by the signal
        let w = t.node(-100, 0), e = t.node(250, 0)
        t.way(.primary, "Broad Street", [w, j, x, e], bits: sidewalkYes)
        t.way(.footway, "", [s, j, n])
        t.way(.footway, "", [s, s2, x, n2, n])
        let r = try await t.route((0, -50), (0, 50))
        XCTAssertEqual(r.distance_m, 340, accuracy: 3)
        XCTAssertEqual(r.steps.filter { $0.kind == .cross(.signals) }.map(\.instruction), ["Cross Broad Street at the signal"])
        XCTAssertTrue(r.notes.isEmpty)
    }

    func testABigRoadCrossedWithNothingMappedIsSaidAsBusy() async throws {
        var t = Town()
        let s = t.node(0, -50), j = t.node(0, 0), n = t.node(0, 50), w = t.node(-100, 0), e = t.node(100, 0)
        t.way(.primary, "Broad Street", [w, j, e], bits: sidewalkYes)
        t.way(.footway, "", [s, j, n])
        let r = try await t.route((0, -50), (0, 50))
        XCTAssertEqual(r.notes.map(\.kind), [.busyCrossing])
        XCTAssertTrue(r.notes[0].text.hasPrefix("Broad Street is a busy road"), r.notes[0].text)
    }

    func testTheTwoHalvesOfADividedStreetAreOneCrossing() async throws {
        var t = Town()
        let s = t.node(0, -50), a = t.node(0, -6), b = t.node(0, 6), n = t.node(0, 50)
        let w1 = t.node(-100, -6), e1 = t.node(100, -6), w2 = t.node(-100, 6), e2 = t.node(100, 6)
        t.way(.secondary, "Divided Road", [w1, a, e1], bits: sidewalkYes)
        t.way(.secondary, "Divided Road", [e2, b, w2], bits: sidewalkYes)
        t.way(.footway, "", [s, a, b, n])
        let r = try await t.route((0, -50), (0, 50))
        XCTAssertEqual(r.steps.map(\.instruction), ["Head north on the footpath", "Cross Divided Road", "Arrive at your destination"])
        XCTAssertEqual(r.crossings, 1)
    }

    func testManyPlainCrossingsAreOneNoteBeforeSettingOut() async throws {
        var t = Town()
        let s = t.node(0, -20)
        var line = [s]
        for i in 0..<4 {
            let j = t.node(0, Double(i) * 80), w = t.node(-50, Double(i) * 80), e = t.node(50, Double(i) * 80)
            t.way(.residential, "Street \(i)", [w, j, e], bits: sidewalkYes)
            line.append(j)
        }
        line.append(t.node(0, 260))
        t.way(.footway, "", line)
        let r = try await t.route((0, -20), (0, 260))
        XCTAssertEqual(r.notes.filter { $0.kind == .crossing }.count, 4)
        XCTAssertEqual(r.overview.map(\.text), ["The map shows no crosswalk or signal at 4 of the streets you cross. Look for one at each, and check traffic both ways before you step out."])
    }

    func testTwoPlainCrossingsDoNotSayTheSameWarningTwice() async throws {
        var t = Town()
        let s = t.node(0, -20)
        var line = [s]
        for i in 0..<2 {
            let j = t.node(0, Double(i) * 80), w = t.node(-50, Double(i) * 80), e = t.node(50, Double(i) * 80)
            t.way(.residential, "Street \(i)", [w, j, e], bits: sidewalkYes)
            line.append(j)
        }
        line.append(t.node(0, 100))
        t.way(.footway, "", line)
        let r = try await t.route((0, -20), (0, 100))
        XCTAssertEqual(r.notes.filter { $0.kind == .crossing }.count, 2, "each is still said on the way")
        XCTAssertEqual(r.overview.map(\.text), ["The map shows no crosswalk or signal at 2 of the streets you cross. Look for one at each, and check traffic both ways before you step out."])
    }

    func testTrackerFollowsTheStepsAndSeesAStray() async throws {
        let r = try await crossroads().route((0, -90), (0, 90))
        var tracker = WalkTracker(route: r)
        var p = tracker.update(Town.point(2, -60), accuracy_m: 5)
        XCTAssertEqual(p.along_m, 30, accuracy: 2)
        XCTAssertEqual(r.steps[p.step].instruction, "Cross Main Street")
        XCTAssertEqual(p.toStep_m, 60, accuracy: 2)
        p = tracker.update(Town.point(0, 20), accuracy_m: 5)
        XCTAssertEqual(r.steps[p.step].kind, .arrive)
        for _ in 0..<2 { p = tracker.update(Town.point(80, 20), accuracy_m: 5) }
        XCTAssertFalse(p.offRoute, "two bad fixes are not yet a stray")
        p = tracker.update(Town.point(80, 20), accuracy_m: 5)
        XCTAssertTrue(p.offRoute)
        p = tracker.update(Town.point(0, 85), accuracy_m: 5)
        XCTAssertTrue(p.arrived)
    }

    func testPoorFixesDoNotCallAStrayOrAnArrival() async throws {
        let r = try await crossroads().route((0, -90), (0, 90))
        var tracker = WalkTracker(route: r)
        for _ in 0..<5 {
            let p = tracker.update(Town.point(200, 90), accuracy_m: 120)
            XCTAssertFalse(p.offRoute)
            XCTAssertFalse(p.arrived)
        }
    }
}
