import XCTest
import LowbridgeEngine
@testable import LowbridgeGuidance

/// Drivers' road reports: what was said, how long it lasts, what is asked and when.
final class RoadReportsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func later(_ s: Double) -> Date { now.addingTimeInterval(s) }
    func point(_ m: Double) -> GeoPoint { GeoPoint(latitude: 36 + m / 111_320, longitude: -79) }
    func report(_ k: ReportKind = .police, _ m: Double = 500, course: Double? = 0, mine: Bool = false, id: String = "a") -> RoadReport {
        RoadReport(id: id, kind: k, at: point(m), course: course, now: now, mine: mine)
    }

    func testKindsAreHeardInPlainWords() {
        XCTAssertEqual(ReportKind.heard("Police")?.kind, .police)
        XCTAssertEqual(ReportKind.heard("there's a cop on the other side")?.otherSide, true)
        XCTAssertEqual(ReportKind.heard("an accident")?.kind, .crash)
        XCTAssertEqual(ReportKind.heard("road closed ahead")?.kind, .closed)
        XCTAssertEqual(ReportKind.heard("road work")?.kind, .construction)
        XCTAssertEqual(ReportKind.heard("debris in the lane")?.kind, .hazard)
        XCTAssertNil(ReportKind.heard("turn up the radio"))
        XCTAssertNil(ReportKind.heard(""))
    }

    func testSilenceAndOtherWordsAreNotAnAnswer() {
        XCTAssertEqual(ReportText.answer("Yes"), true)
        XCTAssertEqual(ReportText.answer("yeah still there"), true)
        XCTAssertEqual(ReportText.answer("No"), false)
        XCTAssertEqual(ReportText.answer("it's not there"), false)
        XCTAssertNil(ReportText.answer(""))
        XCTAssertNil(ReportText.answer("I know"))
    }

    func testEachKindExpiresAndAYesRenewsItOnlySoFar() {
        var r = report()
        XCTAssertTrue(r.live(later(1799)))
        XCTAssertFalse(r.live(later(1800)))
        XCTAssertTrue(report(.construction).live(later(7 * 3600)))
        for i in 1...10 { r.answer(true, now: later(Double(i) * 1000)) }
        XCTAssertTrue(r.live(later(3 * 1800 - 1)))
        XCTAssertFalse(r.live(later(3 * 1800)))
    }

    func testTwoSayingGoneRemoveIt() {
        var r = report()
        r.answer(false, now: now)
        XCTAssertFalse(r.gone)
        r.answer(false, now: now)
        XCTAssertTrue(r.gone)
    }

    func testTheWordingSaysHowSureItIs() {
        var r = report()
        XCTAssertEqual(ReportText.status(r, now: later(240)), "Reported 4 min ago · not confirmed")
        XCTAssertEqual(ReportText.short(r), "not confirmed")
        r.answer(true, now: later(300))
        XCTAssertEqual(ReportText.status(r, now: later(480)), "2 drivers · 3 min ago")
        r.answer(false, now: later(480))
        XCTAssertEqual(ReportText.status(r, now: later(480)), "2 drivers · 3 min ago · 1 says gone")
        XCTAssertEqual(ReportText.status(report(mine: true), now: later(20)), "Your report · just now")
    }

    func testTheServersListAndThePhonesAreMerged() {
        var server = report(id: "srv"); server.yes = 1
        let unsent = report(.hazard, 2000, mine: true, id: "local")
        let same = report(mine: true, id: "dup")  // the same police, not yet given the server's id
        let out = ReportRules.merged(server: [server], phone: [unsent, same], mine: ["srv"], now: now)
        XCTAssertEqual(out.map(\.id), ["srv", "local"])
        XCTAssertTrue(out[0].mine)
        XCTAssertTrue(ReportRules.merged(server: [server], phone: [], mine: [], now: later(2000)).isEmpty, "expired")
    }

    func testStillThereIsAskedOnceAfterPassingAndOnlyWhenQuiet() {
        var ask = StillThere()
        let r = report()
        func at(_ m: Double, quiet: Bool = true, _ t: Double) -> String? { ask.due([r], here: point(m), course: 0, quiet: quiet, now: later(t))?.id }
        XCTAssertNil(at(300, 0))
        XCTAssertNil(at(490, 10))
        XCTAssertNil(at(540, 12), "still beside it")
        XCTAssertNil(at(600, quiet: false, 14), "a turn is near")
        XCTAssertEqual(at(640, 16), "a")
        XCTAssertNil(at(700, 18), "asked once")
    }

    func testStillThereIsNotAskedOfTheReporterTheOtherWayOrTooOften() {
        var ask = StillThere()
        func drive(_ rs: [RoadReport], course: Double, from t: Double) -> [String] {
            stride(from: 300.0, through: 900, by: 50).enumerated().compactMap { i, m in
                ask.due(rs, here: point(m), course: course, quiet: true, now: later(t + Double(i)))?.id
            }
        }
        XCTAssertEqual(drive([report(mine: true)], course: 0, from: 0), [])
        XCTAssertEqual(drive([report()], course: 180, from: 0), [])
        XCTAssertEqual(drive([report()], course: 0, from: 100), ["a"])
        XCTAssertEqual(drive([report(id: "b")], course: 0, from: 160), [], "too soon after the last question")
        XCTAssertEqual(drive([report(id: "c")], course: 0, from: 600), ["c"])
    }

    func testSquaresMatchTheServers() {
        XCTAssertEqual(ReportTiles.key(36.0004, -78.9004), "360:-790")
        let w = ReportTiles.wanted(here: point(0), ahead: (0...1000).map { point(Double($0) * 100) })
        XCTAssertEqual(w.first, "360:-790")
        XCTAssertLessThanOrEqual(w.count, ReportTiles.max)
        XCTAssertEqual(Set(w).count, w.count)
    }

    func testTheServersAnswerIsReadWithItsOwnAges() throws {
        let w = try JSONDecoder().decode(ReportWire.self, from: Data(#"{"reports":[{"id":"x","kind":"crash","lat":36,"lon":-79,"course":null,"age_s":120,"seen_s":60,"left_s":900,"yes":1,"no":0},{"id":"y","kind":"meteor","lat":0,"lon":0,"course":null,"age_s":0,"seen_s":0,"left_s":1,"yes":0,"no":0}]}"#.utf8))
        let out = (w.reports ?? []).compactMap { $0.report(now: now) }
        XCTAssertEqual(out.map(\.id), ["x"])
        XCTAssertEqual(out.first?.seen, later(-60))
        XCTAssertEqual(out.first?.expires, later(900))
    }
}
