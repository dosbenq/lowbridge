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
}
