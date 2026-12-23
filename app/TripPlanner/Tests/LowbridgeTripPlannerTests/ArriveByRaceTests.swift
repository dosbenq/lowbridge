import XCTest
@testable import LowbridgeTripPlanner

/// NAV-25b (issue #372): the arrive-by departure must be the one for the newest deadline and route, whatever order the requests finish in.
final class ArriveByRaceTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ min: Double) -> Date { now.addingTimeInterval(min * 60) }
    /// A trip that takes `min` minutes at any hour.
    func flat(_ min: Double) -> (Date) async -> Double? { { _ in min * 60 } }

    /// The departure a settled request leaves: the deadline minus the drive, the stop time and the buffer.
    func expected(deadline: Date, stops: Int, drive min: Double) -> Date {
        ArriveByRefiner.target(deadline: deadline, stops: stops, driveS: min * 60).addingTimeInterval(-min * 60)
    }

    func testOneRequestSettlesOnTheDeparture() async {
        let ov = DepartureOverride(); let dl = at(180)
        ov.set(departAt: nil, arriveBy: dl)
        let o = await ArriveByRefiner.refine(override: ov, generation: ov.generation, deadline: dl, stops: 1, firstDuration: 600, now: now, duration: flat(10))
        guard case .solved(let r) = o else { return XCTFail("\(o)") }
        XCTAssertEqual(r.departure, expected(deadline: dl, stops: 1, drive: 10))
        XCTAssertEqual(ov.departure(now: now), r.departure)
    }

    /// Two deadlines in a row: the request for the first one is replaced, but it still runs to its end and writes late.
    func testLateWriteFromAReplacedRequestDoesNotChangeTheDeparture() async {
        let ov = DepartureOverride()
        let d1 = at(120), d2 = at(240)
        ov.set(departAt: nil, arriveBy: d1)
        var first1Current = true
        // request 1 (for d1) is replaced by request 2 (for d2) before it ends
        ov.set(departAt: nil, arriveBy: d2); first1Current = false
        let o2 = await ArriveByRefiner.refine(override: ov, generation: 2, deadline: d2, stops: 1, firstDuration: 600, now: now, duration: flat(10))
        guard case .solved(let r2) = o2 else { return XCTFail("\(o2)") }
        let good = ov.departure(now: now)
        XCTAssertEqual(good, expected(deadline: d2, stops: 1, drive: 10))
        // the old request finishes now, still believing in its older, longer route and in the deadline it read late
        let o1 = await ArriveByRefiner.refine(override: ov, generation: 1, deadline: d2, stops: 0, firstDuration: 1800, now: now,
                                              isCurrent: { first1Current }, duration: flat(30))
        XCTAssertEqual(o1, .superseded)
        XCTAssertEqual(ov.departure(now: now), good, "a replaced request must not move the departure")
        XCTAssertEqual(ov.departure(now: now), r2.departure)
    }

    /// What the failing UI run did: a stop is added (route A is replaced by route B with the stop), then the deadline changes.
    func testStopAddedJustBeforeTheDeadlineChange() async {
        let ov = DepartureOverride()
        let d1 = at(200), d2 = at(260)
        ov.set(departAt: nil, arriveBy: d1)
        var aCurrent = true
        // route A (no stop, 8 min) is still being refined when the stop is added and the deadline moves
        ov.set(departAt: nil, arriveBy: d2); aCurrent = false
        let b = await ArriveByRefiner.refine(override: ov, generation: 2, deadline: d2, stops: 1, firstDuration: 600, now: now, duration: flat(10))
        guard case .solved(let rb) = b else { return XCTFail("\(b)") }
        _ = await ArriveByRefiner.refine(override: ov, generation: 1, deadline: d2, stops: 0, firstDuration: 480, now: now, isCurrent: { aCurrent }, duration: flat(8))
        XCTAssertEqual(ov.departure(now: now), rb.departure, "the departure belongs to the newest route (with the stop)")
        XCTAssertEqual(ov.departure(now: now), expected(deadline: d2, stops: 1, drive: 10))
    }

    /// A stale write passed straight to the override (the solver's closure writing before it checks) is dropped once the timing changed.
    func testStaleGenerationWriteIsIgnored() {
        let ov = DepartureOverride()
        ov.set(departAt: nil, arriveBy: at(300))
        let g = ov.generation
        ov.set(departAt: nil, arriveBy: at(400))
        ov.setExplicit(at(100), hint: 600, generation: g)
        XCTAssertNotEqual(ov.departure(now: now), at(100))
        ov.setExplicit(at(200), hint: 600, generation: ov.generation)
        XCTAssertEqual(ov.departure(now: now), at(200))
    }
}
