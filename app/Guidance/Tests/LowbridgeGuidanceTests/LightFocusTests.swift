import LowbridgeEngine
import XCTest
@testable import LowbridgeGuidance

/// The animated traffic light: which light has the focus, what the car is doing about it, and how it is drawn.
final class LightFocusTests: XCTestCase {
    func w(_ k: RoadWarning.Kind, _ at: Double) -> RoadWarning { RoadWarning(kind: k, at_m: at, location: GeoPoint(latitude: 35, longitude: -78 + at / 1e5)) }
    var lights: [RoadWarning] { [w(.stop, 100), w(.signals, 400), w(.signals, 700)] }

    func testApproachWaitLeaveThenTheNextLight() {
        var t = LightFocusTracker()
        XCTAssertNil(t.update(lights, traveled_m: 200, speed_mps: 12))  // 200 m out
        XCTAssertEqual(t.update(lights, traveled_m: 260, speed_mps: 12)?.phase, .approach)
        XCTAssertEqual(t.update(lights, traveled_m: 370, speed_mps: 0.3)?.phase, .waiting)
        XCTAssertEqual(t.update(lights, traveled_m: 373, speed_mps: 1.8)?.phase, .waiting)  // creeping up in the queue
        XCTAssertEqual(t.update(lights, traveled_m: 385, speed_mps: 5)?.phase, .leaving)
        XCTAssertEqual(t.update(lights, traveled_m: 405, speed_mps: 8)?.phase, .leaving)  // just past the node
        XCTAssertNil(t.update(lights, traveled_m: 450, speed_mps: 12))  // the next light is still far
        let next = t.update(lights, traveled_m: 560, speed_mps: 12)
        XCTAssertEqual(next?.phase, .approach)
        XCTAssertEqual(next?.key, lights[2].placeKey)
    }

    func testStoppedShortOfTheWaitDistanceIsNotWaiting() {
        var t = LightFocusTracker()
        XCTAssertEqual(t.update(lights, traveled_m: 300, speed_mps: 0)?.phase, .approach)  // 100 m back: traffic, not the light
    }

    func testAFixWithoutSpeedKeepsThePhaseAndJitterKeepsTheFocus() {
        var t = LightFocusTracker()
        XCTAssertEqual(t.update(lights, traveled_m: 370, speed_mps: nil)?.phase, .approach)
        _ = t.update(lights, traveled_m: 370, speed_mps: 0)
        XCTAssertEqual(t.update(lights, traveled_m: 370, speed_mps: nil)?.phase, .waiting)
        var j = LightFocusTracker()
        XCTAssertNotNil(j.update(lights, traveled_m: 251, speed_mps: 10))
        XCTAssertNotNil(j.update(lights, traveled_m: 240, speed_mps: 10))  // 160 m: held
        XCTAssertNil(j.update(lights, traveled_m: 225, speed_mps: 10))
    }

    func testSmallSignsLeaveOutTheFocusedLightAndOneHiddenBehindItsMast() {
        let ws = [w(.signals, 100), w(.stop, 160), w(.signals, 220), w(.signals, 400)]
        XCTAssertEqual(LightFocus.smallSigns(ws, focused: nil), ws)
        XCTAssertEqual(LightFocus.smallSigns(ws, focused: ws[0].placeKey), [ws[1], ws[3]])  // the stop sign stays
        XCTAssertEqual(LightFocus.smallSigns(ws, focused: ws[2].placeKey), [ws[0], ws[1], ws[3]])  // 180 m past it: drawn
    }

    func testNoSignalsNoFocus() {
        var t = LightFocusTracker()
        XCTAssertNil(t.update([w(.stop, 50)], traveled_m: 0, speed_mps: 0))
        XCTAssertNil(t.update([], traveled_m: 0, speed_mps: 0))
    }

    func testTheMastRisesAndSettles() {
        let start = LightPulse.at(.approach, shown_s: 0, phase_s: 0, still: false)
        XCTAssertEqual(start.opacity, 0)
        XCTAssertEqual(start.drop, LightPulse.drop_pt, accuracy: 0.001)
        let settled = LightPulse.at(.approach, shown_s: 2, phase_s: 2, still: false)
        XCTAssertEqual(settled.opacity, 1)
        XCTAssertEqual(settled.drop, 0, accuracy: 0.001)
    }

    func testRingsStayWithinDrawableValues() {
        for phase in [LightFocus.Phase.approach, .waiting, .leaving] {
            for i in 0..<400 {
                let s = Double(i) / 40
                let p = LightPulse.at(phase, shown_s: s, phase_s: s, still: false)
                for r in [p.disc, p.ripple1, p.ripple2] {
                    XCTAssertTrue((0...110).contains(r.radius) && (0...1).contains(r.fill) && (0...1).contains(r.stroke) && r.width >= 0, "\(phase) at \(s): \(r)")
                }
            }
        }
    }

    func testReduceMotionIsOneStillRingAndTheFadeEndsAtNothing() {
        XCTAssertEqual(LightPulse.at(.approach, shown_s: 0, phase_s: 0, still: true), LightPulse.at(.approach, shown_s: 9, phase_s: 7, still: true))
        let gone = LightPulse.at(.waiting, shown_s: 5, phase_s: 3, still: false).faded(gone_s: LightPulse.fade_s)
        XCTAssertEqual([gone.opacity, gone.disc.fill, gone.disc.stroke, gone.ripple1.stroke], [0, 0, 0, 0])
    }
}
