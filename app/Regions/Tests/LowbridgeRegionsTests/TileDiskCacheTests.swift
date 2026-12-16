import Foundation
import XCTest
@testable import LowbridgeRegions

final class TileDiskCacheTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appending(path: "tilecache-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private func blob(_ n: Int, _ b: UInt8 = 7) -> Data { Data(repeating: b, count: n) }

    func testPutGetAndSize() {
        let c = TileDiskCache(directory: dir)
        XCTAssertNil(c.get("v1/14/1/2"))
        c.put("v1/14/1/2", blob(100)); c.put("v1/14/1/3", blob(50))
        XCTAssertEqual(c.get("v1/14/1/2"), blob(100))
        XCTAssertEqual(c.totalBytes, 150)
        c.put("v1/14/1/2", blob(10))  // replace
        XCTAssertEqual(c.totalBytes, 60)
        XCTAssertEqual(c.count, 2)
    }

    func testLeastRecentlyUsedGoesFirst() {
        let c = TileDiskCache(directory: dir, limitBytes: 1000)
        for i in 0..<10 { c.put("v/\(i)", blob(100)) }  // exactly full
        XCTAssertEqual(c.totalBytes, 1000)
        _ = c.get("v/0")  // 0 is now the most recently used
        c.put("v/10", blob(100))  // over the cap: evicts down to 900, oldest first (1 and 2)
        XCTAssertNotNil(c.get("v/0"))
        XCTAssertNil(c.get("v/1"))
        XCTAssertNotNil(c.get("v/10"))
        XCTAssertLessThanOrEqual(c.totalBytes, 1000)
    }

    func testLoweringTheLimitEvictsImmediately() {
        let c = TileDiskCache(directory: dir, limitBytes: 10_000)
        for i in 0..<20 { c.put("v/\(i)", blob(100)) }
        c.limitBytes = 500
        XCTAssertLessThanOrEqual(c.totalBytes, 500)
        XCTAssertNotNil(c.get("v/19"), "the newest survive")
    }

    func testSurvivesARelaunchAndKeepsOrder() {
        do {
            let c = TileDiskCache(directory: dir)
            c.put("v/a", blob(10)); c.put("v/b", blob(20))
        }
        let c2 = TileDiskCache(directory: dir)
        XCTAssertEqual(c2.totalBytes, 30)
        XCTAssertEqual(c2.get("v/b"), blob(20))
    }

    func testVersionsAreDroppedWhole() {
        let c = TileDiskCache(directory: dir)
        c.put("old/14/1/1", blob(10)); c.put("new/14/1/1", blob(10)); c.put("new/d/0-10", blob(5))
        c.remove(versionsExcept: ["new"])
        XCTAssertNil(c.get("old/14/1/1"))
        XCTAssertNotNil(c.get("new/14/1/1"))
        XCTAssertEqual(c.totalBytes, 15)
        c.remove(version: "new")
        XCTAssertEqual(c.totalBytes, 0)
    }

    func testClearAndOversizeEntry() {
        let c = TileDiskCache(directory: dir, limitBytes: 100)
        c.put("v/big", blob(500))
        XCTAssertNil(c.get("v/big"), "bigger than the whole cache: not kept")
        c.put("v/a", blob(50)); c.clear()
        XCTAssertEqual(c.totalBytes, 0)
        XCTAssertNil(c.get("v/a"))
        c.put("v/a", blob(5))
        XCTAssertEqual(c.get("v/a"), blob(5), "usable after a clear")
    }
}
