import Foundation
import XCTest
@testable import LowbridgeRegions

/// WW-7. `Fixtures/cells` was made by scripts/ww/pack_cells.py from three stand-in cells (each file is its key, repeated).
final class CellArchiveTests: XCTestCase {
    let fixtures = Bundle.module.resourceURL!.appending(path: "Fixtures/cells")
    var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appending(path: "cellarchive-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// Reads fixture files, counts the reads, and can be switched off (no network) or made to corrupt what it returns.
    final class Server: @unchecked Sendable {
        let root: URL, lock = NSLock()
        var reads = 0, offline = false, corrupt = false
        init(_ root: URL) { self.root = root }
        struct Source: ByteSource {
            let server: Server, name: String
            func read(offset: UInt64, length: Int) async throws -> Data {
                let (off, bad) = server.lock.withLock { server.reads += 1; return (server.offline, server.corrupt) }
                if off { throw URLError(.notConnectedToInternet) }
                var d = try await FileByteSource(url: server.root.appending(path: name)).read(offset: offset, length: length)
                if bad, d.starts(with: Data("cell ".utf8)) { d[d.startIndex] = 0 }
                return d
            }
        }
    }

    func archive(_ server: Server) -> CellArchive {
        CellArchive(version: "v1", cache: TileDiskCache(directory: dir)) { Server.Source(server: server, name: $0) }
    }
    func body(_ key: String) -> Data { Data(String(repeating: "cell \(key) ", count: 40).utf8) }

    func testReadsEachCellFromItsLevelFile() async throws {
        let a = archive(Server(fixtures))
        for key in ["local/10/282/404", "local/10/283/404", "mid/8/70/101"] {
            let d = try await a.file(key + ".cell.xz")
            XCTAssertEqual(d, body(key), key)
        }
        XCTAssertEqual(a.stats.cache, 0)
    }

    func testASecondReadAndARelaunchComeFromTheCacheWithoutTheNetwork() async throws {
        let s = Server(fixtures), a = archive(s)
        _ = try await a.index()
        _ = try await a.file("local/10/282/404.cell.xz")
        s.lock.withLock { s.offline = true }
        let again = archive(s)
        let before = s.reads
        _ = try await again.index()
        let d = try await again.file("local/10/282/404.cell.xz")
        XCTAssertEqual(d, body("local/10/282/404"))
        XCTAssertEqual(s.reads, before)
        XCTAssertEqual(again.stats, CellArchive.Stats(network: 0, networkBytes: 0, cache: 1))
    }

    func testOfflineWithoutACachedCellThrows() async throws {
        let s = Server(fixtures), a = archive(s)
        _ = try await a.index()
        s.lock.withLock { s.offline = true }
        do { _ = try await a.file("mid/8/70/101.cell.xz"); XCTFail("expected an error") } catch { XCTAssertTrue(error is URLError) }
    }

    func testACellThatDoesNotMatchItsSha256IsRefusedAndNotCached() async throws {
        let s = Server(fixtures), a = archive(s)
        _ = try await a.index()
        s.lock.withLock { s.corrupt = true }
        do { _ = try await a.file("local/10/282/404.cell.xz"); XCTFail("expected an error") } catch {
            XCTAssertEqual(error as? CellArchive.Failure, .wrongBytes("local/10/282/404"))
        }
        s.lock.withLock { s.corrupt = false }
        let d = try await a.file("local/10/282/404.cell.xz")
        XCTAssertEqual(d, body("local/10/282/404"))
    }

    /// Every cell asked for is in the answer, in an optimized build too (CI runs both); a failure is thrown.
    func testSeveralCellsAtOnce() async throws {
        let s = Server(fixtures), keys = ["local/10/282/404", "local/10/283/404", "mid/8/70/101"], paths = keys.map { $0 + ".cell.xz" }
        for width in [1, 2, 6] {
            try? FileManager.default.removeItem(at: dir)
            let a = archive(s), got = try await a.files(paths, parallel: width)
            XCTAssertEqual(got, Dictionary(uniqueKeysWithValues: keys.map { ($0 + ".cell.xz", body($0)) }))
            XCTAssertEqual(a.stats.network, 4)  // with cells.json
        }
        do { _ = try await archive(s).files(paths + ["local/10/1/1.cell.xz"], parallel: 2); XCTFail("expected an error") } catch {
            XCTAssertEqual(error as? CellArchive.Failure, .unknownCell("local/10/1/1"))
        }
    }

    func testUnknownCellAndBadPath() async throws {
        let a = archive(Server(fixtures))
        do { _ = try await a.file("local/10/1/1.cell.xz"); XCTFail() } catch { XCTAssertEqual(error as? CellArchive.Failure, .unknownCell("local/10/1/1")) }
        do { _ = try await a.file("../secrets"); XCTFail() } catch { XCTAssertEqual(error as? CellArchive.Failure, .badPath("../secrets")) }
    }

    func testABasemapVersionSwitchInAnotherCacheLeavesCellsAlone() async throws {
        let s = Server(fixtures), a = archive(s)
        _ = try await a.file("local/10/282/404.cell.xz")
        let tiles = TileProvider(version: "pending", remote: nil, cache: TileDiskCache(directory: dir.appending(path: "../tiles-\(UUID().uuidString)")))
        await tiles.use(version: "20261215", remote: nil)
        s.lock.withLock { s.offline = true }
        _ = try await archive(s).file("local/10/282/404.cell.xz")
    }
}
