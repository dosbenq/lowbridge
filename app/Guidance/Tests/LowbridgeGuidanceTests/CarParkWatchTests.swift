import XCTest
@testable import LowbridgeGuidance

final class CarParkWatchTests: XCTestCase {
    private let destination = GeoPoint(latitude: 36.0, longitude: -78.9)
    private let car = [AudioOutput(kind: .bluetooth, name: "Family Car")]
    private let speaker = [AudioOutput(kind: .other, name: "Speaker")]
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Metres north of the destination.
    private func point(_ m: Double) -> GeoPoint { GeoPoint(latitude: destination.latitude + m / 111_195, longitude: destination.longitude) }

    /// A watch on a drive, with a clock: one fix a second.
    private struct Drive {
        var watch = CarParkWatch()
        var t: Date
        var events: [CarParkWatch.Event] = []
        let test: CarParkWatchTests

        mutating func fixes(_ n: Int, at m: Double, speed: Double, _ outputs: [AudioOutput], accuracy: Double = 5, navigating: Bool = true, arrived: Bool = false) {
            for _ in 0..<n {
                t += 1
                if let e = watch.fix(test.point(m), speed_mps: speed, accuracy_m: accuracy, outputs: outputs,
                                     destination: navigating ? test.destination : nil, arrived: arrived, at: t) { events.append(e) }
            }
        }
    }

    private func drive() -> Drive {
        var d = Drive(t: t0, test: self)
        d.watch.begin()
        return d
    }

    /// Sixty seconds of driving toward the destination, then stopped `m` short of it.
    private func driveAndStop(_ outputs: [AudioOutput], at m: Double = 100) -> Drive {
        var d = drive()
        d.fixes(60, at: 2000, speed: 15, outputs)
        d.fixes(5, at: m, speed: 0, outputs)
        return d
    }

    func testCarAudioGoingNearTheDestinationSavesTheCarsPosition() {
        var d = driveAndStop(car, at: 250)
        d.fixes(3, at: 260, speed: 1.3, speaker)  // walking away
        XCTAssertEqual(d.events, [.parked(point(250))])
    }

    func testCarPlayCountsToo() {
        var d = driveAndStop([AudioOutput(kind: .carPlay, name: "CarPlay")])
        d.fixes(1, at: 100, speed: 0, speaker)
        XCTAssertEqual(d.events, [.parked(point(100))])
    }

    func testHeadphonesAreNotACar() {
        var d = driveAndStop([AudioOutput(kind: .bluetooth, name: "Sam's AirPods Pro")])
        d.fixes(3, at: 100, speed: 0, speaker)
        XCTAssertEqual(d.events, [])
    }

    func testHeadphonesPutOnAfterParkingAreNotACar() {
        var d = driveAndStop(speaker)
        d.fixes(90, at: 100, speed: 1, [AudioOutput(kind: .bluetooth, name: "WH-1000")])
        d.fixes(3, at: 100, speed: 0, speaker)
        XCTAssertEqual(d.events, [])
    }

    func testAShortSpellOfDrivingDoesNotMakeACar() {
        var d = drive()
        d.fixes(30, at: 2000, speed: 15, car)
        d.fixes(3, at: 100, speed: 0, car)
        d.fixes(3, at: 100, speed: 0, speaker)
        XCTAssertEqual(d.events, [])
    }

    func testAFuelStopFarFromTheDestinationSavesNothing() {
        var d = driveAndStop(car, at: 5000)
        d.fixes(3, at: 5000, speed: 0, speaker)
        XCTAssertEqual(d.events, [])
    }

    func testADropoutWhileMovingSavesNothing() {
        var d = drive()
        d.fixes(60, at: 400, speed: 12, car)
        d.fixes(3, at: 300, speed: 12, speaker)
        XCTAssertEqual(d.events, [])
    }

    func testAStopNearTheDestinationIsTakenBackWhenTheCarDrivesOn() {
        var d = driveAndStop(car, at: 500)
        d.fixes(120, at: 500, speed: 0, speaker)  // engine off a while
        d.fixes(5, at: 500, speed: 0, car)        // back in
        d.fixes(15, at: 450, speed: 10, car)
        XCTAssertEqual(d.events, [.parked(point(500)), .droveOff])
        d.fixes(5, at: 80, speed: 0, car)
        d.fixes(1, at: 80, speed: 0, speaker)
        XCTAssertEqual(d.events.last, .parked(point(80)))
    }

    func testAGlitchIsTakenBackEvenIfTheCarNeverShowsAgain() {
        var d = driveAndStop(car, at: 500)
        d.fixes(20, at: 500, speed: 0, speaker)
        d.fixes(15, at: 400, speed: 10, speaker)
        XCTAssertEqual(d.events, [.parked(point(500)), .droveOff])
    }

    func testARideFromTheCarParkDoesNotTakeTheSpotAway() {
        var d = driveAndStop(car)
        d.fixes(300, at: 100, speed: 0, speaker)
        d.fixes(60, at: 900, speed: 15, speaker)  // a train
        XCTAssertEqual(d.events, [.parked(point(100))])
    }

    func testSwitchingOffAfterDoneStillSaves() {
        var d = driveAndStop(car)
        d.watch.end(at: d.t)
        d.fixes(30, at: 100, speed: 0, car, navigating: false)
        d.fixes(1, at: 100, speed: 0, speaker, navigating: false)
        XCTAssertEqual(d.events, [.parked(point(100))])
    }

    func testLongAfterTheDriveNothingIsSaved() {
        var d = driveAndStop(car)
        d.watch.end(at: d.t)
        d.t += CarParkWatch.afterDrive_s + 60
        d.fixes(5, at: 100, speed: 0, car, navigating: false)
        d.fixes(1, at: 100, speed: 0, speaker, navigating: false)
        XCTAssertEqual(d.events, [])
    }

    func testTheSystemsOwnNoticeWorksWithoutAnotherFix() {
        var d = driveAndStop(car)
        d.t += 90  // in a garage: no fixes
        XCTAssertEqual(d.watch.removed(car, at: d.t), .parked(point(100)))
        XCTAssertNil(d.watch.removed(car, at: d.t + 1), "once")
    }

    func testAnOldPositionIsNotSaved() {
        var d = driveAndStop(car)
        XCTAssertNil(d.watch.removed(car, at: d.t + CarParkWatch.spotAge_s + 1))
    }

    func testAPoorFixDoesNotMoveTheSpot() {
        var d = driveAndStop(car, at: 100)
        d.fixes(5, at: 180, speed: 0, car, accuracy: 120)
        d.fixes(1, at: 180, speed: 0, speaker, accuracy: 120)
        XCTAssertEqual(d.events, [.parked(point(100))])
    }

    func testNoAnswerAboutTheOutputsIsNotADisconnect() {
        var d = driveAndStop(car)
        d.fixes(5, at: 100, speed: 0, [])
        XCTAssertEqual(d.events, [])
    }

    func testTheSecondShortDriveNeedsNoNewProof() {
        var d = driveAndStop(car, at: 700)
        d.watch.end(at: d.t)
        d.watch.begin()
        d.fixes(20, at: 500, speed: 8, car)
        d.fixes(5, at: 50, speed: 0, car)
        d.fixes(1, at: 50, speed: 0, speaker)
        XCTAssertEqual(d.events, [.parked(point(50))])
    }

    func testTheDriversOwnSaveStands() {
        var d = driveAndStop(car)
        d.watch.standDown()
        d.fixes(3, at: 100, speed: 0, speaker)
        XCTAssertEqual(d.events, [])
    }

    func testArrivedCountsAsNearWhereverThePinIs() {
        var d = drive()
        d.fixes(60, at: 3000, speed: 15, car)
        d.fixes(5, at: 900, speed: 0, car, arrived: true)
        d.fixes(1, at: 900, speed: 0, speaker, arrived: true)
        XCTAssertEqual(d.events, [.parked(point(900))])
    }
}
