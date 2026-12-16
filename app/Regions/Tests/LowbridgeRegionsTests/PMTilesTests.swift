import CryptoKit
import Foundation
import XCTest
@testable import LowbridgeRegions

final class PMTilesTests: XCTestCase {
    func testTileIDs() {
        // From the spec's examples and the reference python library (`pmtiles.tile.zxy_to_tileid`).
        XCTAssertEqual(PMTiles.tileID(z: 0, x: 0, y: 0), 0)
        XCTAssertEqual(PMTiles.tileID(z: 1, x: 0, y: 0), 1)
        XCTAssertEqual(PMTiles.tileID(z: 1, x: 0, y: 1), 2)
        XCTAssertEqual(PMTiles.tileID(z: 1, x: 1, y: 1), 3)
        XCTAssertEqual(PMTiles.tileID(z: 1, x: 1, y: 0), 4)
        for (z, x, y, id) in [(5, 8, 12, 527), (8, 71, 100, 33764), (10, 287, 402, 540230), (12, 1150, 1608, 8643691),
                              (14, 4601, 6434, 138299074), (14, 0, 0, 89478485), (3, 2, 3, 32)] as [(Int, Int, Int, UInt64)] {
            XCTAssertEqual(PMTiles.tileID(z: z, x: x, y: y), id, "z\(z)/\(x)/\(y)")
        }
    }

    func testDirectoryColumnsAndOffsetRule() throws {
        // 3 entries: ids 5, 7, 20; runs 1, 3, 0 (a leaf pointer); lengths 10, 20, 30; offsets: 0 means "right after the previous".
        let d = Data([3, 5, 2, 13, 1, 3, 0, 10, 20, 30, 1, 0, 101])
        let e = try PMTiles.parseDirectory(d)
        XCTAssertEqual(e.map(\.tileID), [5, 7, 20])
        XCTAssertEqual(e.map(\.offset), [0, 10, 100])
        XCTAssertEqual(PMTiles.find(e, 5)?.tileID, 5)
        XCTAssertNil(PMTiles.find(e, 6), "past the run of tile 5")
        XCTAssertEqual(PMTiles.find(e, 9)?.tileID, 7, "inside the run of 7 (7, 8, 9)")
        XCTAssertNil(PMTiles.find(e, 10))
        XCTAssertEqual(PMTiles.find(e, 99)?.isLeaf, true, "ids past a leaf pointer go to that leaf")
        XCTAssertNil(PMTiles.find(e, 4))
        XCTAssertThrowsError(try PMTiles.parseDirectory(Data([200])))
    }

    func testHeaderRejectsOtherFiles() {
        XCTAssertThrowsError(try PMTilesHeader(Data(repeating: 0, count: 127)))
        XCTAssertThrowsError(try PMTilesHeader(Data("PMTiles".utf8)))
    }

    /// The NC extract (`data/lb013/nc-z14.pmtiles`, git-ignored) against hashes made with the reference python reader.
    func testReadsRealTilesLikeTheReferenceReader() async throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let file = root.appending(path: "data/lb013/nc-z14.pmtiles")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: file.path), "no NC extract here")
        let r = PMTilesReader(source: FileByteSource(url: file))
        let h = try await r.header()
        XCTAssertEqual([h.minZoom, h.maxZoom], [0, 14])
        XCTAssertEqual(h.minLon, -84.33, accuracy: 0.001)
        let expect: [(Int, Int, Int, String?)] = [
            (0, 0, 0, "d8e74839926b1a54"), (5, 8, 12, "ac45a64cf8ddfadc"), (8, 71, 100, "3e1855c3c59c0684"),
            (10, 287, 402, "bce709cbea47ddd2"), (12, 1150, 1608, "564f736613a48916"), (14, 4601, 6434, "ccbb7fdf8ed95b81"),
            (7, 35, 50, "7de349d999926b04"), (11, 564, 809, "0391286462207459"), (13, 2256, 3238, "f1e096d8fe838b69"),
            (14, 4512, 6477, "90d36eba5c68037f"), (14, 4434, 6456, "b501d9a818b3b366"), (3, 2, 3, "c4ebf90543a3c380"),
            (14, 0, 0, nil), (11, 583, 808, "3450ed69bc8fafb9"), (9, 142, 203, "98073b9cd6b9b781"),
            (14, 4535, 6482, "61c1118514932324"), (11, 552, 816, "1d0ab026ecaf583c"), (14, 4657, 6487, "3533176dad343634"),
            (9, 140, 201, "deac600febdd8efc"),
        ]
        for (z, x, y, hash) in expect {
            let t = try await r.tile(z: z, x: x, y: y)
            XCTAssertEqual(t.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined().prefix(16).description }, hash, "z\(z)/\(x)/\(y)")
        }
        let c = try await r.covers(z: 14, x: 0, y: 0)
        XCTAssertFalse(c, "a tile far outside the file's bounds is not covered")
        let d = try await r.covers(z: 12, x: 1150, y: 1608)
        XCTAssertTrue(d)
    }
}
