import Foundation
import XCTest
@testable import LowbridgeRegions

/// A tiny PMTiles v3 file built in memory: one root directory (no leaves, uncompressed), tiles of the given ids.
private func makeArchive(tiles: [(z: Int, x: Int, y: Int, bytes: Data)], bounds: (Double, Double, Double, Double) = (-180, -85, 180, 85)) -> Data {
    let sorted = tiles.map { (PMTiles.tileID(z: $0.z, x: $0.x, y: $0.y), $0.bytes) }.sorted { $0.0 < $1.0 }
    func varint(_ v: UInt64) -> [UInt8] { var v = v, o: [UInt8] = []; repeat { var b = UInt8(v & 0x7f); v >>= 7; if v > 0 { b |= 0x80 }; o.append(b) } while v > 0; return o }
    var dir = varint(UInt64(sorted.count)), last: UInt64 = 0
    for (id, _) in sorted { dir += varint(id - last); last = id }
    for _ in sorted { dir += varint(1) }
    for (_, b) in sorted { dir += varint(UInt64(b.count)) }
    var off: UInt64 = 0
    for (_, b) in sorted { dir += varint(off + 1); off += UInt64(b.count) }
    var h = [UInt8](repeating: 0, count: 127)
    h.replaceSubrange(0..<7, with: Array("PMTiles".utf8)); h[7] = 3
    func put64(_ o: Int, _ v: UInt64) { for i in 0..<8 { h[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xff) } }
    func put32(_ o: Int, _ v: Double) { let n = UInt32(bitPattern: Int32(v * 1e7)); for i in 0..<4 { h[o + i] = UInt8((n >> (8 * UInt32(i))) & 0xff) } }
    put64(8, 127); put64(16, UInt64(dir.count)); put64(56, UInt64(127 + dir.count)); put64(64, off)
    h[97] = 1; h[98] = 2; h[100] = 0; h[101] = 14
    put32(102, bounds.0); put32(106, bounds.1); put32(110, bounds.2); put32(114, bounds.3)
    return Data(h) + Data(dir) + sorted.reduce(Data()) { $0 + $1.1 }
}

private final class MemorySource: ByteSource, @unchecked Sendable {
    var data: Data, reads = 0, fail = false
    private let lock = NSLock()
    init(_ d: Data) { data = d }
    func read(offset: UInt64, length: Int) async throws -> Data {
        lock.withLock { reads += 1 }
        if fail { throw URLError(.notConnectedToInternet) }
        let end = min(Int(offset) + length, data.count)
        return Int(offset) >= end ? Data() : data.subdata(in: Int(offset)..<end)
    }
}

final class TileProviderTests: XCTestCase {
    private var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appending(path: "tp-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }
    private let a = Data("tile-a".utf8), b = Data("tile-b-from-network".utf8), s = Data("tile-saved".utf8)

    private func answer(_ x: TileProvider.Answer) -> (String, String)? {
        switch x { case .tile(let d, let src): (String(decoding: d, as: UTF8.self), src.rawValue); default: nil }
    }

    func testOrderSavedThenCacheThenNetwork() async throws {
        let net = MemorySource(makeArchive(tiles: [(14, 100, 200, a), (14, 101, 200, b)]))
        let area = MemorySource(makeArchive(tiles: [(14, 100, 200, s)], bounds: (-1, -1, 1, 1)))  // a saved area near 0,0
        let cache = TileDiskCache(directory: dir)
        let p = TileProvider(version: "v1", remote: PMTilesReader(source: net), saved: [PMTilesReader(source: area)], cache: cache)
        // 14/100/200 is far from the saved area's bounds, so it is not "covered": cache, then network
        var r = await p.tile(version: "v1", z: 14, x: 100, y: 200)
        XCTAssertEqual(answer(r)?.1, "network")
        r = await p.tile(version: "v1", z: 14, x: 100, y: 200)
        XCTAssertEqual(answer(r)?.1, "cache")
        let n = await p.stats
        XCTAssertEqual(n.network, 1); XCTAssertEqual(n.cache, 1)
    }

    func testSavedAreaAnswersForEverythingInsideItsBounds() async throws {
        let area = makeArchive(tiles: [(14, 8192, 8192, s)], bounds: (-1, -1, 1, 1))
        let net = MemorySource(makeArchive(tiles: [(14, 8192, 8192, a), (14, 8193, 8192, b)]))
        let p = TileProvider(version: "v1", remote: PMTilesReader(source: net), saved: [PMTilesReader(source: MemorySource(area))], cache: TileDiskCache(directory: dir))
        var r = await p.tile(version: "v1", z: 14, x: 8192, y: 8192)
        XCTAssertEqual(answer(r)?.0, "tile-saved")
        r = await p.tile(version: "v1", z: 14, x: 8193, y: 8192)  // inside the bounds but not in the saved file
        if case .empty = r {} else { XCTFail("a saved area is authoritative inside its bounds: \(r)") }
        XCTAssertEqual(net.reads, 0, "no network for anything a saved area covers")
    }

    func testOfflineWithWarmCacheAndWithout() async throws {
        let net = MemorySource(makeArchive(tiles: [(14, 100, 200, a), (14, 101, 200, b)]))
        let p = TileProvider(version: "v1", remote: PMTilesReader(source: net), cache: TileDiskCache(directory: dir))
        _ = await p.tile(version: "v1", z: 14, x: 100, y: 200)
        net.fail = true
        var r = await p.tile(version: "v1", z: 14, x: 100, y: 200)
        XCTAssertEqual(answer(r)?.1, "cache", "warm cache still draws offline")
        r = await p.tile(version: "v1", z: 14, x: 101, y: 200)
        if case .unavailable = r {} else { XCTFail("cold tile offline is unavailable, not empty: \(r)") }
        let st = await p.stats
        XCTAssertEqual(st.failed, 1)
    }

    func testAbsentTileIsEmptyAndNotAnError() async throws {
        let net = MemorySource(makeArchive(tiles: [(14, 100, 200, a)]))
        let p = TileProvider(version: "v1", remote: PMTilesReader(source: net), cache: TileDiskCache(directory: dir))
        let r = await p.tile(version: "v1", z: 14, x: 5, y: 5)
        if case .empty = r {} else { XCTFail("\(r)") }
    }

    func testNewVersionDropsTheOldCacheAndDirectoriesAreNotStale() async throws {
        let cache = TileDiskCache(directory: dir)
        let v1 = MemorySource(makeArchive(tiles: [(14, 100, 200, a)]))
        let p = TileProvider(version: "v1", remote: PMTilesReader(source: v1, directoryCache: cache, cachePrefix: "v1"), cache: cache)
        let t1 = await p.tile(version: "v1", z: 14, x: 100, y: 200)
        XCTAssertEqual(answer(t1)?.0, "tile-a")
        XCTAssertGreaterThan(cache.totalBytes, 0)
        // v2 moves the tile: a fresh reader (own directories) under a new version
        let v2 = MemorySource(makeArchive(tiles: [(14, 100, 200, b)]))
        await p.use(version: "v2", remote: PMTilesReader(source: v2, directoryCache: cache, cachePrefix: "v2"))
        let t2 = await p.tile(version: "v2", z: 14, x: 100, y: 200)
        XCTAssertEqual(answer(t2)?.0, "tile-b-from-network")
        XCTAssertNil(cache.get("v1/14/100/200"), "the old version's tiles are gone")
        let t3 = await p.tile(version: "v1", z: 14, x: 100, y: 200)
        if case .empty = t3 {} else { XCTFail("a request for the old version is empty") }
    }

    func testConcurrentRequestsForOneTileShareOneFetch() async throws {
        let net = MemorySource(makeArchive(tiles: [(14, 100, 200, a)]))
        let p = TileProvider(version: "v1", remote: PMTilesReader(source: net), cache: TileDiskCache(directory: dir))
        await withTaskGroup(of: Void.self) { g in for _ in 0..<20 { g.addTask { _ = await p.tile(version: "v1", z: 14, x: 100, y: 200) } } }
        let st = await p.stats
        XCTAssertLessThanOrEqual(st.network + st.cache, 2, "the rest shared an answer in flight or hit the cache")
        XCTAssertEqual(st.network, 1)
    }

    func testDirectoriesAreCachedOnDiskForAWarmStart() async throws {
        let cache = TileDiskCache(directory: dir)
        let src = MemorySource(makeArchive(tiles: [(14, 100, 200, a)]))
        let r1 = PMTilesReader(source: src, directoryCache: cache, cachePrefix: "v1")
        _ = try await r1.tile(z: 14, x: 100, y: 200)
        let before = src.reads
        let r2 = PMTilesReader(source: src, directoryCache: cache, cachePrefix: "v1")  // a new launch
        _ = try await r2.header()
        XCTAssertEqual(src.reads, before, "the header and root directory came from disk")
    }
}
