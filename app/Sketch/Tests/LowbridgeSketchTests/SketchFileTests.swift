import XCTest
@testable import LowbridgeSketch

final class SketchFileTests: XCTestCase {
    private let pts = [SketchPoint(lat: 35.7796, lon: -78.6382), SketchPoint(lat: 35.9132, lon: -79.0558)]

    func testJSONShape() throws {
        let json = try String(decoding: SketchFile(name: "Raleigh to Chapel Hill", points: pts).encoded(), as: UTF8.self)
        XCTAssertEqual(json, #"{"name":"Raleigh to Chapel Hill","points":[[35.7796,-78.6382],[35.9132,-79.0558]],"schema":"lowbridge.sketch.v1"}"#)
    }

    func testRoundTrip() throws {
        let f = SketchFile(name: "Loop", points: pts + [pts[0]])
        XCTAssertEqual(try SketchFile.decode(f.encoded()), f)
    }

    func testDecodesHandWrittenJSON() throws {
        let f = try SketchFile.decode(Data(#"{"schema":"lowbridge.sketch.v1","name":"x","points":[[1,2],[3.5,-4]]}"#.utf8))
        XCTAssertEqual(f.points, [SketchPoint(lat: 1, lon: 2), SketchPoint(lat: 3.5, lon: -4)])
    }

    func testCoordinatesRoundedToSixDecimals() throws {
        let f = SketchFile(name: "r", points: [SketchPoint(lat: 35.123456789, lon: -78.987654321), pts[1]])
        XCTAssertEqual(try SketchFile.decode(f.encoded()).points[0], SketchPoint(lat: 35.123457, lon: -78.987654))
    }

    func testRejectsBadFiles() {
        func decode(_ s: String) throws { _ = try SketchFile.decode(Data(s.utf8)) }
        XCTAssertThrowsError(try decode(#"{"schema":"other","name":"x","points":[[1,2],[3,4]]}"#)) { XCTAssertEqual($0 as? SketchError, .wrongSchema("other")) }
        XCTAssertThrowsError(try decode(#"{"schema":"lowbridge.sketch.v1","name":"x","points":[[1,2]]}"#)) { XCTAssertEqual($0 as? SketchError, .tooFewPoints(1)) }
        XCTAssertThrowsError(try decode(#"{"schema":"lowbridge.sketch.v1","name":"x","points":[[1,2],[91,4]]}"#)) { XCTAssertEqual($0 as? SketchError, .badCoordinate(index: 1)) }
        XCTAssertThrowsError(try decode(#"{"schema":"lowbridge.sketch.v1","name":"x","points":[[1,2],[3,4,5]]}"#))
        XCTAssertThrowsError(try SketchFile(name: "x", points: [pts[0]]).encoded())
    }

    func testWriteAndReadFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sketch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sub").appendingPathComponent(SketchFile.fileName(for: "Sunday loop!"))
        XCTAssertEqual(url.lastPathComponent, "sunday-loop.json")
        let f = SketchFile(name: "Sunday loop!", points: pts)
        try f.write(to: url)
        XCTAssertEqual(try SketchFile.read(from: url), f)
    }

    func testFileNameFallback() {
        XCTAssertEqual(SketchFile.fileName(for: "  ***  "), "sketch.json")
        XCTAssertEqual(SketchFile.fileName(for: "../../etc/passwd"), "etc-passwd.json")
    }
}
