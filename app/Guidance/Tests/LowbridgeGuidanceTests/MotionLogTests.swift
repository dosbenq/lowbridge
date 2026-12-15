import Foundation
import XCTest
@testable import LowbridgeGuidance

/// LB-070: the record-mode log format, and replaying a log into the detector.
final class MotionLogTests: XCTestCase {
    func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "lb070-\(UUID().uuidString).jsonl")
    }

    func testLinesRoundTrip() throws {
        let records: [MotionLog.Record] = [
            .motion(.init(t: 1.25, rotationRate: SIMD3(0.01234, -0.5, 0), gravity: SIMD3(0.1, -0.98, -0.05),
                          userAcceleration: SIMD3(0.002, 0, -0.01), attitude: SIMD4(0.1, 0.2, 0.3, 0.9))),
            .location(.init(t: 2, latitude: 1.5, longitude: -2.25, accuracy: 4.5, speed: 27.3, speedAccuracy: 0.5,
                            course: 181.5, courseAccuracy: 3)),
            .location(.init(t: 3, latitude: nil, longitude: nil, accuracy: 5, speed: -1)),
            .mark(.init(t: 4.5, label: "left")),
            .mark(.init(t: 5, label: "a \"quoted\" note")),
        ]
        for r in records {
            let line = MotionLog.line(r)
            XCTAssertFalse(line.contains("\n"))
            XCTAssertEqual(MotionLog.parse(Substring(line)), r, line)
        }
        let h = MotionLog.Header(started: Date(timeIntervalSince1970: 1_800_000_000), motionHz: 50, positions: false, note: "x")
        XCTAssertEqual(MotionLog.parse(Substring(MotionLog.line(.header(h)))), .header(h))
    }

    func testPositionsLeftOut() {
        let line = MotionLog.line(.location(.init(t: 1, latitude: nil, longitude: nil, accuracy: 5, speed: 20)))
        XCTAssertFalse(line.contains("lat"))
        XCTAssertFalse(line.contains("lon"))
    }

    func testWriterAndReaderToleratesACutOffLine() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try MotionLog.Writer(url: url, header: .init(started: Date(), motionHz: 50, positions: true))
        w.append(.motion(.init(t: 0.02, rotationRate: SIMD3(0, 0, 0.1), gravity: SIMD3(0, 0, -1))))
        w.append(.location(.init(t: 0.5, latitude: 0.5, longitude: 0.5, accuracy: 3, speed: 10)))
        w.append(.mark(.init(t: 0.7, label: "right")))
        try w.close()
        // A crash mid-write leaves half a line at the end.
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data("{\"k\":\"m\",\"t\":0.04,\"r\":[0,".utf8))
        try h.close()
        let log = try MotionLog.read(contentsOf: url)
        XCTAssertEqual(log.motion.count, 1)
        XCTAssertEqual(log.locations.count, 1)
        XCTAssertEqual(log.marks.map(\.label), ["right"])
        XCTAssertEqual(log.damagedLines, 1)
        XCTAssertTrue(log.header.positions)
        // Creating over an existing log fails rather than overwriting it.
        XCTAssertThrowsError(try MotionLog.Writer(url: url, header: .init(started: Date(), motionHz: 50, positions: true)))
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try MotionLog.read("{\"type\":\"FeatureCollection\"}\n"))
        XCTAssertThrowsError(try MotionLog.read("{\"k\":\"h\",\"format\":\"lowbridge-motion\",\"version\":99,\"started\":\"2026-12-15T00:00:00Z\",\"motionHz\":50,\"positions\":false}"))
    }

    /// Record a synthetic drive the way the app does (motion at 50 Hz, a fix a second, the passenger's marks), read it
    /// back and replay it: the detector finds the same lane changes as live, and they match the marks.
    func testReplayMatchesLiveAndMarks() throws {
        let trace = SyntheticMotion.make([.straight(seconds: 10), .laneChange(.left, seconds: 5), .straight(seconds: 10),
                                          .curve(degrees: 25, radius: 600), .straight(seconds: 8),
                                          .laneChange(.right, seconds: 4), .straight(seconds: 10)],
                                         speed: 28, noise: .mounted, mount: SIMD3(0.2, -1.0, 0.4), seed: 70)
        let live = LaneChangeEvaluation.run(trace).events
        XCTAssertEqual(live.map(\.direction), [.left, .right])

        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try MotionLog.Writer(url: url, header: .init(started: Date(), motionHz: 50, positions: false))
        var j = 0
        for m in trace.motion {
            while j < trace.speeds.count, trace.speeds[j].t <= m.t {
                w.append(.location(.init(t: trace.speeds[j].t, latitude: nil, longitude: nil, accuracy: 5, speed: trace.speeds[j].speed)))
                j += 1
            }
            w.append(.motion(.init(t: m.t, rotationRate: m.rotationRate, gravity: m.gravity)))
        }
        for t in trace.truth { w.append(.mark(.init(t: t.end + 1.5, label: t.direction.rawValue))) }
        try w.close()

        let log = try MotionLog.read(contentsOf: url)
        let replayed = log.laneChanges()
        XCTAssertEqual(replayed.map(\.direction), live.map(\.direction))
        for (a, b) in zip(replayed, live) { XCTAssertEqual(a.start, b.start, accuracy: 0.05) }  // only rounding differs
        let s = LaneChangeEvaluation.score(events: replayed, truths: log.markedLaneChanges(), seconds: log.duration)
        XCTAssertEqual(s.hits, 2)
        XCTAssertEqual(s.falseAlarms, 0)
        // About 7 KB per second of driving with positions left out: 25 MB an hour.
        let bytes = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as! Int
        XCTAssertLessThan(Double(bytes) / log.duration, 9000)
    }
}
