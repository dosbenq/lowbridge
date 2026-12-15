import XCTest
@testable import LowbridgeRegions

final class RegionsTests: XCTestCase {
    let sha = String(repeating: "ab", count: 32)
    func region(_ v: String = "2026.12.15", id: String = "nc") -> Region {
        Region(id: id, name: "North Carolina", bbox: [-84.3, 33.8, -75.4, 36.6], dataVersion: v, files: [
            RegionFile(role: .graph, name: "g.graph", url: "g.graph", size: 10, sha256: sha),
            RegionFile(role: .tiles, name: "t.pmtiles", url: "https://example.org/t.pmtiles", size: 5, sha256: sha)])
    }
    func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func testManifestRoundTripAndSnakeCase() throws {
        let data = try JSONEncoder().encode(RegionManifest(regions: [region()]))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"data_version\""))
        let m = try RegionManifest.decode(data)
        XCTAssertEqual(m.regions, [region()])
        XCTAssertEqual(m.regions[0].size, 15)
    }

    func testManifestRejectsBadInput() throws {
        func decode(_ edit: (inout RegionManifest) -> Void) throws {
            var m = RegionManifest(regions: [region()]); edit(&m)
            _ = try RegionManifest.decode(JSONEncoder().encode(m))
        }
        XCTAssertThrowsError(try decode { $0.format = "x" })
        XCTAssertThrowsError(try decode { $0.version = 2 })
        XCTAssertThrowsError(try decode { $0.regions[0].id = "../x" })
        XCTAssertThrowsError(try decode { $0.regions[0].files[0].name = "a/b" })
        XCTAssertThrowsError(try decode { $0.regions[0].files[0].sha256 = "zz" })
        XCTAssertThrowsError(try decode { $0.regions[0].files[1].name = "g.graph" })
        XCTAssertThrowsError(try RegionManifest.decode(Data("{}".utf8)))
    }

    func testRelativeAndAbsoluteURLs() {
        let base = URL(string: "http://localhost:8000/sub/manifest.json")!
        XCTAssertEqual(RegionManifest.url(of: region().files[0], manifest: base)?.absoluteString, "http://localhost:8000/sub/g.graph")
        XCTAssertEqual(RegionManifest.url(of: region().files[1], manifest: base)?.absoluteString, "https://example.org/t.pmtiles")
    }

    func testVersionCompare() {
        XCTAssertEqual(compareVersions("2026.12.15", "2026.12.15"), .orderedSame)
        XCTAssertEqual(compareVersions("2026.12.15", "2026.12.16"), .orderedAscending)
        XCTAssertEqual(compareVersions("2026.9", "2026.12"), .orderedAscending)  // numeric, not text
        XCTAssertEqual(compareVersions("2027", "2026.12.31"), .orderedDescending)
        XCTAssertEqual(compareVersions("1.0", "1"), .orderedSame)
        XCTAssertEqual(compareVersions("1.0.1", "1"), .orderedDescending)
    }

    func testStatus() {
        let t = Transfer(.downloading, done: 5, total: 20)
        XCTAssertEqual(RegionStatus.of(available: region(), installed: nil, transfer: nil), .notInstalled)
        XCTAssertEqual(RegionStatus.of(available: region(), installed: nil, transfer: t), .transfer(t))
        XCTAssertEqual(RegionStatus.of(available: region(), installed: region(), transfer: nil), .installed)
        XCTAssertEqual(RegionStatus.of(available: nil, installed: region(), transfer: nil), .installed)  // no manifest loaded
        XCTAssertEqual(RegionStatus.of(available: region("2026.12.16"), installed: region(), transfer: nil), .updateAvailable(installed: "2026.12.15"))
        XCTAssertEqual(RegionStatus.of(available: region("2026.12.14"), installed: region(), transfer: nil), .installed)
        XCTAssertEqual(RegionStatus.of(available: region("2026.12.16"), installed: region(), transfer: t), .transfer(t))  // an update in progress
        XCTAssertEqual(t.fraction, 0.25)
        XCTAssertEqual(Transfer(.paused, done: 0, total: 0).fraction, 0)
    }

    /// #147: the regions folder is excluded from backups (the files can be downloaded again).
    func testRegionsFolderIsExcludedFromBackup() throws {
        let docs = tmp(), p = RegionPaths(documents: docs)
        defer { try? FileManager.default.removeItem(at: docs) }
        try p.prepareRoot()
        try p.prepareRoot()  // safe to repeat
        let values = try docs.appending(path: "regions").resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testInstallSwapDeleteAndResolution() throws {
        let docs = tmp(), p = RegionPaths(documents: docs), fm = FileManager.default
        // Nothing installed: the flat legacy file in Documents.
        XCTAssertEqual(p.url(.graph, active: nil), docs.appending(path: "north-carolina.graph"))
        // Stage and install v1.
        try fm.createDirectory(at: p.staging("nc"), withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: p.staging("nc").appending(path: "g.graph"))
        XCTAssertEqual(p.stagedIDs(), ["nc"])
        try p.install(region())
        XCTAssertEqual(p.stagedIDs(), [])
        XCTAssertEqual(p.installedIDs(), ["nc"])
        XCTAssertEqual(p.installed("nc")?.dataVersion, "2026.12.15")
        XCTAssertEqual(p.url(.graph, active: "nc"), p.dir("nc").appending(path: "g.graph"))
        XCTAssertEqual(p.url(.graph, active: "other"), p.dir("nc").appending(path: "g.graph"))  // falls to an installed region
        XCTAssertEqual(p.url(.search, active: "nc"), docs.appending(path: "north-carolina.search.sqlite"))  // role not in region
        // Update swaps the whole folder; files of the old version are gone.
        try fm.createDirectory(at: p.staging("nc"), withIntermediateDirectories: true)
        try Data("v2".utf8).write(to: p.staging("nc").appending(path: "g.graph"))
        try p.install(region("2026.12.16"))
        XCTAssertEqual(try String(contentsOf: p.dir("nc").appending(path: "g.graph")), "v2")
        XCTAssertEqual(p.installed("nc")?.dataVersion, "2026.12.16")
        XCTAssertEqual(p.installedIDs(), ["nc"])
        // Delete frees the folder; resolution is back to the flat file.
        try p.delete("nc")
        XCTAssertEqual(p.installedIDs(), [])
        XCTAssertEqual(p.url(.graph, active: "nc"), docs.appending(path: "north-carolina.graph"))
    }

    func testSha256() throws {
        let f = tmp().appending(path: "f"); try Data("abc".utf8).write(to: f)
        XCTAssertEqual(try sha256Hex(of: f), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    // MARK: rejecting corrupt downloads (#131)

    func sha(of d: String) throws -> String { let f = tmp().appending(path: "x"); try Data(d.utf8).write(to: f); return try sha256Hex(of: f) }

    /// A region whose one file is "good-data" (9 bytes); `staged` seeds staging with that file's content.
    func fixture(staged: String? = nil, installedV1: Bool = false) throws -> (RegionPaths, Region, URL) {
        let docs = tmp(), p = RegionPaths(documents: docs), fm = FileManager.default
        let good = "good-data"
        let r = Region(id: "nc", name: "NC", bbox: [0, 0, 1, 1], dataVersion: "2", files: [
            RegionFile(role: .graph, name: "g.graph", url: "g.graph", size: Int64(good.utf8.count), sha256: try sha(of: good))])
        if installedV1 {
            try fm.createDirectory(at: p.staging("nc"), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: p.staging("nc").appending(path: "g.graph"))
            var v1 = r; v1.dataVersion = "1"
            try p.install(v1)
        }
        try fm.createDirectory(at: p.staging("nc"), withIntermediateDirectories: true)
        if let staged { try Data(staged.utf8).write(to: p.staging("nc").appending(path: "g.graph")) }
        return (p, r, docs)
    }

    func assertOldInstallUntouched(_ p: RegionPaths) throws {
        XCTAssertEqual(try String(contentsOf: p.dir("nc").appending(path: "g.graph")), "old")
        XCTAssertEqual(p.installed("nc")?.dataVersion, "1")
        XCTAssertEqual(p.installedIDs(), ["nc"])
    }

    func testVerifyAcceptsMatchAndNamesTheFailure() throws {
        let (_, r, _) = try fixture()
        let f = tmp().appending(path: "f")
        try Data("good-data".utf8).write(to: f)
        XCTAssertNoThrow(try verify(f, against: r.files[0]))
        try Data("good-dat!".utf8).write(to: f)  // same size, wrong sha256
        XCTAssertThrowsError(try verify(f, against: r.files[0])) { XCTAssertEqual($0 as? VerifyFailure, .checksum("g.graph")) }
        try Data("good".utf8).write(to: f)  // wrong size
        XCTAssertThrowsError(try verify(f, against: r.files[0])) { XCTAssertEqual($0 as? VerifyFailure, .size("g.graph")) }
        XCTAssertThrowsError(try verify(tmp().appending(path: "none"), against: r.files[0])) { XCTAssertEqual($0 as? VerifyFailure, .missing("g.graph")) }
    }

    func testDownloadedFileWithWrongSha256IsRejectedAndNotKept() throws {
        let (p, r, _) = try fixture(installedV1: true)
        let part = p.staging("nc").appending(path: "g.graph.part")
        try Data("good-dat!".utf8).write(to: part)  // right size, wrong content
        XCTAssertThrowsError(try p.accept(part: part, as: r.files[0], region: "nc")) { XCTAssertEqual($0 as? VerifyFailure, .checksum("g.graph")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.staging("nc").appending(path: "g.graph").path))  // never kept
        try assertOldInstallUntouched(p)
    }

    func testDownloadedFileWithWrongSizeIsRejectedAndNotKept() throws {
        let (p, r, _) = try fixture(installedV1: true)
        let part = p.staging("nc").appending(path: "g.graph.part")
        try Data("truncated".prefix(4).utf8).write(to: part)
        XCTAssertThrowsError(try p.accept(part: part, as: r.files[0], region: "nc")) { XCTAssertEqual($0 as? VerifyFailure, .size("g.graph")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.staging("nc").appending(path: "g.graph").path))
        try assertOldInstallUntouched(p)
    }

    func testGoodDownloadIsAcceptedThenCommitted() throws {
        let (p, r, _) = try fixture(installedV1: true)
        let part = p.staging("nc").appending(path: "g.graph.part")
        try Data("good-data".utf8).write(to: part)
        try p.accept(part: part, as: r.files[0], region: "nc")
        try p.commit(r)
        XCTAssertEqual(try String(contentsOf: p.dir("nc").appending(path: "g.graph")), "good-data")
        XCTAssertEqual(p.installed("nc")?.dataVersion, "2")
        XCTAssertEqual(p.stagedIDs(), [])
    }

    /// The real bug this found: a file already in staging (left by an earlier manifest) was installed unchecked.
    func testCommitRejectsStaleStagedFileAndLeavesInstalledRegionAlone() throws {
        for bad in ["good-dat!", "short"] {  // wrong sha256, wrong size
            let (p, r, _) = try fixture(staged: bad, installedV1: true)
            try Data("x".utf8).write(to: p.staging("nc").appending(path: "g.graph.resume"))
            XCTAssertThrowsError(try p.commit(r)) { XCTAssertTrue($0 is VerifyFailure) }
            XCTAssertEqual(p.stagedIDs(), [], "staging is cleaned up")
            XCTAssertFalse(FileManager.default.fileExists(atPath: p.staging("nc").path))
            try assertOldInstallUntouched(p)
        }
    }

    func testCommitRejectsMissingFileAndNothingIsInstalledOnFirstInstall() throws {
        let (p, r, _) = try fixture()  // staging exists but is empty
        XCTAssertThrowsError(try p.commit(r)) { XCTAssertEqual($0 as? VerifyFailure, .missing("g.graph")) }
        XCTAssertEqual(p.stagedIDs(), [])
        XCTAssertEqual(p.installedIDs(), [])
        XCTAssertNil(p.installed("nc"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.dir("nc").path))
    }

    func testCommitDropsStrayStagingFiles() throws {
        let (p, r, _) = try fixture(staged: "good-data")
        try Data("junk".utf8).write(to: p.staging("nc").appending(path: "other.resume"))
        try p.commit(r)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p.dir("nc").path).sorted(), ["g.graph", "installed.json"])
    }

    func testStatusShowsTheErrorAfterARejectedDownload() throws {
        let (p, r, _) = try fixture(staged: "good-dat!", installedV1: true)
        let err = try XCTUnwrap({ () -> Error? in do { try p.commit(r) } catch { return error }; return nil }())
        let t = Transfer.failed(err, done: 9, total: r.size)
        XCTAssertEqual(t.phase, .failed("g.graph: size or checksum does not match the manifest"))
        XCTAssertEqual(RegionStatus.of(available: r, installed: p.installed("nc"), transfer: t), .transfer(t))
        // Once the failed transfer is dismissed the old install is still what the list shows.
        XCTAssertEqual(RegionStatus.of(available: r, installed: p.installed("nc"), transfer: nil), .updateAvailable(installed: "1"))
    }
}

final class LegacyTests: XCTestCase {
    let flat: [String: Int64] = ["north-carolina.graph": 10, "nc.pmtiles": 20, "north-carolina.search.sqlite": 5, "speed_factors.json": 1]

    func testPlanMigratesWhenNoRegion() {
        guard case .migrate(let r, let move) = LegacyMigration.plan(flat: flat, migrating: nil, installedRoles: [], hasInstalled: false) else { return XCTFail() }
        XCTAssertEqual(r.id, "north-carolina"); XCTAssertEqual(r.dataVersion, "local"); XCTAssertEqual(r.size, 36)
        XCTAssertEqual(Set(r.files.map(\.role)), [.graph, .tiles, .search, .speeds])
        XCTAssertEqual(Set(move), Set(flat.keys))
    }

    func testPlanIgnoresSpeedsAlone() {
        XCTAssertEqual(LegacyMigration.plan(flat: ["speed_factors.json": 1], migrating: nil, installedRoles: [], hasInstalled: false), .nothing)
        XCTAssertEqual(LegacyMigration.plan(flat: [:], migrating: nil, installedRoles: [], hasInstalled: false), .nothing)
    }

    func testPlanRemovesOnlyDuplicatesOfInstalledRoles() {
        guard case .remove(let names, let d) = LegacyMigration.plan(flat: flat, migrating: nil, installedRoles: [.graph, .tiles], hasInstalled: true) else { return XCTFail() }
        XCTAssertEqual(Set(names), ["nc.pmtiles", "north-carolina.graph"]); XCTAssertFalse(d)
        XCTAssertEqual(LegacyMigration.plan(flat: [:], migrating: nil, installedRoles: [.graph], hasInstalled: true), .nothing)
    }

    func testPlanResumesAndDiscardsLeftoverMigrating() {
        guard case .migrate(let r, let move) = LegacyMigration.plan(flat: ["nc.pmtiles": 20], migrating: ["north-carolina.graph": 10], installedRoles: [], hasInstalled: false) else { return XCTFail() }
        XCTAssertEqual(r.size, 30); XCTAssertEqual(move, ["nc.pmtiles"])
        XCTAssertEqual(LegacyMigration.plan(flat: [:], migrating: ["north-carolina.graph": 10], installedRoles: [.graph], hasInstalled: true), .remove(flat: [], discardMigrating: true))
    }

    func write(_ dir: URL, _ name: String, _ n: Int) { try! Data(repeating: 7, count: n).write(to: dir.appending(path: name)) }
    func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
    }

    func testMigrateMovesOnceAndIsIdempotent() throws {
        let d = tmp(), p = RegionPaths(documents: d)
        for (n, s) in flat { write(d, n, Int(s)) }
        write(d, "other.txt", 3)
        XCTAssertEqual(try p.migrateLegacy(), .migrated(id: "north-carolina", files: 4, bytes: 36))
        XCTAssertEqual(p.installedIDs(), ["north-carolina"])
        XCTAssertEqual(p.installed("north-carolina")?.dataVersion, "local")
        for n in flat.keys { XCTAssertFalse(FileManager.default.fileExists(atPath: d.appending(path: n).path)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: d.appending(path: "other.txt").path))
        XCTAssertEqual(p.url(.graph, active: nil), p.dir("north-carolina").appending(path: "north-carolina.graph"))
        XCTAssertEqual(try p.migrateLegacy(), .none)
    }

    func testResumesAfterCrashMidMigration() throws {
        let d = tmp(), p = RegionPaths(documents: d)
        try FileManager.default.createDirectory(at: p.migrating("north-carolina"), withIntermediateDirectories: true)
        write(p.migrating("north-carolina"), "north-carolina.graph", 10)  // already moved before the crash
        write(d, "nc.pmtiles", 20)
        XCTAssertEqual(try p.migrateLegacy(), .migrated(id: "north-carolina", files: 2, bytes: 30))
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.migrating("north-carolina").path))
        XCTAssertEqual(p.installed("north-carolina")?.files.count, 2)
    }

    func testRemovesFlatDuplicatesOnceWhenRegionInstalled() throws {
        let d = tmp(), p = RegionPaths(documents: d)
        let dir = p.dir("nc"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        write(dir, "g.graph", 10)
        try JSONEncoder().encode(Region(id: "nc", name: "NC", bbox: [0, 0, 1, 1], dataVersion: "2026.12.15",
            files: [RegionFile(role: .graph, name: "g.graph", url: "g", size: 10, sha256: String(repeating: "a", count: 64))])).write(to: dir.appending(path: "installed.json"))
        for (n, s) in flat { write(d, n, Int(s)) }
        XCTAssertEqual(try p.migrateLegacy(), .removed(files: 1, bytes: 10))
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.appending(path: "north-carolina.graph").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: d.appending(path: "nc.pmtiles").path))  // no installed tiles: kept as fallback
        XCTAssertEqual(try p.migrateLegacy(), .none)
    }
}

@MainActor
final class Recorder { var events: [String] = [] }

@MainActor
final class FakeConsumer: RegionDataConsumer {
    let consumerName: String
    let rec: Recorder
    init(_ name: String, _ rec: Recorder) { consumerName = name; self.rec = rec }
    func close() async { rec.events.append("close \(consumerName)"); await Task.yield() }
    func reopen() async { rec.events.append("reopen \(consumerName)"); await Task.yield() }
}

final class ReloaderTests: XCTestCase {
    struct Boom: Error {}

    @MainActor func testClosesThenSwapsThenReopensInReverse() async throws {
        let rec = Recorder()
        let r = RegionReloader([FakeConsumer("engine", rec), FakeConsumer("search", rec), FakeConsumer("tiles", rec)])
        let v = try await r.change { rec.events.append("swap"); return 7 }
        XCTAssertEqual(v, 7)
        XCTAssertEqual(rec.events, ["close engine", "close search", "close tiles", "swap",
                                    "reopen tiles", "reopen search", "reopen engine"])
        XCTAssertFalse(r.changing)
    }

    @MainActor func testReopensEvenWhenTheSwapThrows() async {
        let rec = Recorder()
        let r = RegionReloader([FakeConsumer("engine", rec), FakeConsumer("tiles", rec)])
        do { try await r.change { rec.events.append("swap"); throw Boom() }; XCTFail("should throw") } catch { XCTAssertTrue(error is Boom) }
        XCTAssertEqual(rec.events, ["close engine", "close tiles", "swap", "reopen tiles", "reopen engine"])
        XCTAssertFalse(r.changing)
        _ = try? await r.change { rec.events.append("again") }  // still usable afterwards
        XCTAssertEqual(rec.events.last, "reopen engine")
    }

    @MainActor func testOverlappingChangesAreSerialized() async throws {
        let rec = Recorder()
        let r = RegionReloader([FakeConsumer("a", rec)])
        async let first: Void = r.change { rec.events.append("swap 1"); try await Task.sleep(nanoseconds: 30_000_000); rec.events.append("swap 1 done") }
        async let second: Void = r.change { rec.events.append("swap 2") }
        async let third: Void = r.change { rec.events.append("swap 3") }
        _ = try await (first, second, third)
        // Each change is a complete close, swap, reopen before the next one starts; all three ran.
        XCTAssertEqual(rec.events.count, 3 * 3 + 1)
        for i in stride(from: 0, to: rec.events.count, by: 1) where rec.events[i] == "close a" {
            XCTAssertTrue(rec.events[i + 1].hasPrefix("swap"))
        }
        let closes = rec.events.indices.filter { rec.events[$0] == "close a" }, reopens = rec.events.indices.filter { rec.events[$0] == "reopen a" }
        XCTAssertEqual(closes.count, 3)
        for (c, o) in zip(closes, reopens) { XCTAssertLessThan(c, o) }
        for (o, c) in zip(reopens, closes.dropFirst()) { XCTAssertLessThan(o, c) }  // a reopen comes before the next close
        XCTAssertFalse(r.changing)
    }
}

final class StagedDownloadTests: XCTestCase {
    func testVerifyStagedKeepsInstalledAndDropsStrays() throws {
        let docs = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let paths = RegionPaths(documents: docs)
        let data = Data("hello".utf8)
        let sha = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        let r = Region(id: "nc", name: "NC", bbox: [0, 0, 1, 1], dataVersion: "2", files: [RegionFile(role: .graph, name: "g.graph", url: "g", size: 5, sha256: sha)])
        try FileManager.default.createDirectory(at: paths.staging("nc"), withIntermediateDirectories: true)
        try data.write(to: paths.staging("nc").appending(path: "g.graph"))
        try paths.saveStaged(StagedDownload(region: r, manifestURL: URL(string: "http://localhost:8000/manifest.json")!))
        XCTAssertEqual(paths.stagedDownload("nc")?.region, r)
        XCTAssertEqual(paths.stagedDownload("nc")?.manifestURL.absoluteString, "http://localhost:8000/manifest.json")
        try paths.verifyStaged(r)  // verify alone leaves the staging folder in place for the swap
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.staging("nc").path))
        XCTAssertNil(paths.stagedDownload("nc"))  // the record is a stray: gone before install
        XCTAssertNil(paths.installed("nc"))
        try paths.install(r)
        XCTAssertEqual(paths.installedIDs(), ["nc"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.dir("nc").appending(path: StagedDownload.fileName).path))
    }
}
