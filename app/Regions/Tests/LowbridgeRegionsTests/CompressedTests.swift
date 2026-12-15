import XCTest
@testable import LowbridgeRegions

/// Compressed downloads (#183). The fixture `Fixtures/sample.bin.xz` was made by Python's lzma module with
/// `app/scripts/make_region_manifest.py compress_xz` (xz container, CRC64, preset 6) from 3,007,056 bytes built as
/// `r = random.Random(183); block = r.randbytes(20000); b"".join(block[i % 7:] + bytes([i % 256]) * 50 for i in range(150))`.
final class CompressedTests: XCTestCase {
    static let plainSize: Int64 = 3_007_056
    static let plainSha = "485609499765ae9e26c681ad3922892aef7f6ba28ed31238ecf3e3a4c0d87b32"
    static let xzSize: Int64 = 21_504
    static let xzSha = "dadcdcad4de874d94a3c86af26ba5d9d0c4d2da60be15fec8cf614333b6c6dc5"
    let fm = FileManager.default

    var xz: URL { Bundle.module.url(forResource: "sample.bin", withExtension: "xz", subdirectory: "Fixtures")! }
    func tmp() -> URL {
        let u = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try! fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    func entry(plainSha: String = plainSha, xzSha: String = xzSha, xzSize: Int64 = xzSize) -> RegionFile {
        RegionFile(role: .graph, name: "g.graph", url: "g.graph", size: Self.plainSize, sha256: plainSha,
                   encoding: .xz, compressedURL: "g.graph.xz", compressedSize: xzSize, compressedSha256: xzSha)
    }
    func region(_ v: String, _ files: [RegionFile]) -> Region {
        Region(id: "nc", name: "North Carolina", bbox: [-84.3, 33.8, -75.4, 36.6], dataVersion: v, files: files)
    }
    /// Staging with a downloaded compressed file called g.graph.part, as the download delegate leaves it.
    func staged(_ bytes: Data? = nil) throws -> (RegionPaths, URL) {
        let p = RegionPaths(documents: tmp())
        try fm.createDirectory(at: p.staging("nc"), withIntermediateDirectories: true)
        let part = p.staging("nc").appending(path: "g.graph.part")
        try (bytes ?? Data(contentsOf: xz)).write(to: part)
        return (p, part)
    }

    // MARK: decode

    func testDecodesPythonMadeXzFileToTheOriginalBytes() throws {
        let out = tmp().appending(path: "out.bin")
        try StreamDecoder.decodeFile(xz, to: out, encoding: .xz)
        XCTAssertEqual(try sha256Hex(of: out), Self.plainSha)
        XCTAssertEqual((try fm.attributesOfItem(atPath: out.path))[.size] as? Int, Int(Self.plainSize))
        XCTAssertEqual(try sha256Hex(of: xz), Self.xzSha)
    }

    func testIncrementalDecodeGivesTheSameBytesWhateverTheChunking() throws {
        let data = try Data(contentsOf: xz)
        for step in [1, 7, 509, 4096, data.count] {
            let d = try StreamDecoder(.xz)
            var out = Data()
            var i = 0
            while i < data.count {
                let j = min(i + step, data.count)
                try d.write(data[i..<j], finish: j == data.count) { out.append(contentsOf: $0) }
                i = j
            }
            XCTAssertTrue(d.isComplete, "step \(step)")
            XCTAssertEqual(Int64(out.count), Self.plainSize, "step \(step)")
            XCTAssertEqual(d.outputBytes, Self.plainSize)
        }
    }

    func testTruncatedCorruptTrailingAndNonXzInputsAreRefused() throws {
        let data = try Data(contentsOf: xz)
        func decode(_ d: Data) throws { try StreamDecoder.decodeFile(try write(d), to: tmp().appending(path: "o"), encoding: .xz) }
        func write(_ d: Data) throws -> URL { let u = tmp().appending(path: "in"); try d.write(to: u); return u }
        // Compression reports a stream cut short as an error at finalize, so it can read as truncated or corrupt; both are refusals.
        let cut: (Error) -> Void = { XCTAssertTrue([.truncated, .corrupt].contains($0 as? DecodeFailure), "\($0)") }
        XCTAssertThrowsError(try decode(data.prefix(data.count / 2)), "", cut)
        XCTAssertThrowsError(try decode(Data()), "", cut)
        var flipped = data; flipped[5000] ^= 0xFF
        XCTAssertThrowsError(try decode(flipped)) { XCTAssertEqual($0 as? DecodeFailure, .corrupt) }
        XCTAssertThrowsError(try decode(data + Data([1, 2, 3]))) { XCTAssertEqual($0 as? DecodeFailure, .trailingData) }
        XCTAssertThrowsError(try decode(Data(repeating: 0x41, count: 4096))) { XCTAssertEqual($0 as? DecodeFailure, .corrupt) }
        // a failed decode leaves no output file behind
        let out = tmp().appending(path: "o")
        XCTAssertThrowsError(try StreamDecoder.decodeFile(try write(data.prefix(100)), to: out, encoding: .xz))
        XCTAssertFalse(fm.fileExists(atPath: out.path))
    }

    // MARK: manifest

    func testManifestWithCompressedVariantRoundTripsAndPicksTheCompressedURL() throws {
        let m = RegionManifest(regions: [region("1", [entry()])])
        let data = try JSONEncoder().encode(m)
        let json = String(decoding: data, as: UTF8.self)
        for k in ["\"encoding\"", "\"compressed_url\"", "\"compressed_size\"", "\"compressed_sha256\""] { XCTAssertTrue(json.contains(k), k) }
        let back = try RegionManifest.decode(data)
        XCTAssertEqual(back, m)
        let f = back.regions[0].files[0]
        XCTAssertEqual(RegionManifest.url(of: f, manifest: URL(string: "http://localhost:8000/m.json")!)?.absoluteString, "http://localhost:8000/g.graph.xz")
        XCTAssertEqual(back.regions[0].size, Self.plainSize)
        XCTAssertEqual(back.regions[0].downloadSize, Self.xzSize)
    }

    func testUncompressedManifestsStillDecodeAndEncodeWithoutTheNewKeys() throws {
        let plain = RegionFile(role: .graph, name: "g.graph", url: "g.graph", size: 10, sha256: Self.plainSha)
        let json = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(json.contains("compressed")); XCTAssertFalse(json.contains("encoding"))
        let r = region("1", [plain])
        XCTAssertEqual(r.downloadSize, r.size)
        XCTAssertEqual(plain.transferSize, 10)
        // a v1.0 manifest (no new keys) decodes
        let v10 = """
        {"format":"lowbridge-regions","version":1,"regions":[{"id":"nc","name":"NC","bbox":[1,2,3,4],"data_version":"1","files":[
        {"role":"graph","name":"g","url":"g","size":3,"sha256":"\(Self.plainSha)"}]}]}
        """
        XCTAssertEqual(try RegionManifest.decode(Data(v10.utf8)).regions[0].files[0].encoding, nil)
    }

    func testCompressedEntryNeedsAllItsFieldsAndAnUnknownEncodingFallsBackToUrl() throws {
        func decode(_ edit: (inout RegionFile) -> Void) throws {
            var f = entry(); edit(&f)
            _ = try RegionManifest.decode(JSONEncoder().encode(RegionManifest(regions: [region("1", [f])])))
        }
        XCTAssertNoThrow(try decode { _ in })
        XCTAssertThrowsError(try decode { $0.compressedURL = nil })
        XCTAssertThrowsError(try decode { $0.compressedSize = nil })
        XCTAssertThrowsError(try decode { $0.compressedSize = 0 })
        XCTAssertThrowsError(try decode { $0.compressedSha256 = "zz" })
        let unknown = """
        {"format":"lowbridge-regions","version":1,"regions":[{"id":"nc","name":"NC","bbox":[1,2,3,4],"data_version":"1","files":[
        {"role":"graph","name":"g","url":"g","size":3,"sha256":"\(Self.plainSha)","encoding":"zstd","compressed_url":"g.zst","compressed_size":2,"compressed_sha256":"\(Self.xzSha)"}]}]}
        """
        // An encoding this build does not know falls back to the uncompressed `url`, which every entry keeps.
        let f = try RegionManifest.decode(Data(unknown.utf8)).regions[0].files[0]
        XCTAssertNil(f.encoding)
        XCTAssertEqual(f.transferURL, "g"); XCTAssertEqual(f.transferSize, 3)
    }

    // MARK: accept, verify

    func testAcceptDecodesVerifiesBothHashesAndKeepsOnlyTheDecompressedFile() throws {
        let (p, part) = try staged()
        try p.accept(part: part, as: entry(), region: "nc")
        let dest = p.staging("nc").appending(path: "g.graph")
        XCTAssertEqual(try sha256Hex(of: dest), Self.plainSha)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: p.staging("nc").path), ["g.graph"])  // no .part, no .dec
    }

    func testAcceptRefusesAWrongCompressedHashWithoutDecoding() throws {
        let (p, part) = try staged()
        XCTAssertThrowsError(try p.accept(part: part, as: entry(xzSha: String(repeating: "0", count: 64)), region: "nc")) {
            XCTAssertEqual($0 as? VerifyFailure, .checksum("g.graph"))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: p.staging("nc").path), [])
    }

    func testAcceptRefusesAWrongDecompressedHash() throws {
        let (p, part) = try staged()
        XCTAssertThrowsError(try p.accept(part: part, as: entry(plainSha: String(repeating: "0", count: 64)), region: "nc")) {
            XCTAssertEqual($0 as? VerifyFailure, .checksum("g.graph"))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: p.staging("nc").path), [])
    }

    func testAcceptRefusesADamagedStreamEvenWhenItsHashIsListed() throws {
        var bad = try Data(contentsOf: xz); bad[9000] ^= 0x55
        let badSha = try { let u = tmp().appending(path: "b"); try bad.write(to: u); return try sha256Hex(of: u) }()
        let (p, part) = try staged(bad)
        XCTAssertThrowsError(try p.accept(part: part, as: entry(xzSha: badSha), region: "nc")) {
            guard case .decode("g.graph", _) = $0 as? VerifyFailure else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: p.staging("nc").path), [])
    }

    func testResumedTransferAppendsCompressedBytesAndThenDecodes() throws {
        let data = try Data(contentsOf: xz), half = data.count / 2
        let (p, part) = try staged(data.prefix(half))  // the connection dropped here
        XCTAssertEqual((try fm.attributesOfItem(atPath: part.path))[.size] as? Int, half)
        // The interrupted file is not an acceptable download: the compressed size check is what tells.
        let h = try FileHandle(forWritingTo: part)     // a Range request for bytes half... appends the rest
        try h.seekToEnd(); try h.write(contentsOf: data.suffix(from: half)); try h.close()
        try p.accept(part: part, as: entry(), region: "nc")
        XCTAssertEqual(try sha256Hex(of: p.staging("nc").appending(path: "g.graph")), Self.plainSha)
    }

    func testAnInterruptedCompressedFileIsRefusedBySize() throws {
        let data = try Data(contentsOf: xz)
        let (p, part) = try staged(data.prefix(data.count / 2))
        XCTAssertThrowsError(try p.accept(part: part, as: entry(), region: "nc")) { XCTAssertEqual($0 as? VerifyFailure, .size("g.graph")) }
        XCTAssertFalse(fm.fileExists(atPath: part.path))
    }

    func testCommitInstallsTheDecompressedFile() throws {
        let (p, part) = try staged()
        let r = region("1", [entry()])
        try p.accept(part: part, as: r.files[0], region: "nc")
        try p.commit(r)
        XCTAssertEqual(try sha256Hex(of: p.dir("nc").appending(path: "g.graph")), Self.plainSha)
        XCTAssertEqual(p.installed("nc"), r)
        XCTAssertEqual(p.stagedIDs(), [])
    }

    // MARK: accounting and per-file reuse

    func testStagedBytesCountTheCompressedFetchNotTheDecompressedFile() throws {
        let (p, part) = try staged()
        let r = region("1", [entry()])
        try p.accept(part: part, as: r.files[0], region: "nc")
        XCTAssertEqual(p.downloadedBytes("nc", reused: [], region: r), Self.xzSize)
        XCTAssertEqual(p.downloadedBytes("nc", reused: [], region: nil), Self.plainSize)  // without the manifest: disk size
        XCTAssertEqual(p.downloadedBytes("nc", reused: ["g.graph"], region: r), 0)
    }

    func testUpdateReusesAFileWhoseDecompressedHashIsUnchangedEvenIfItsCompressedFormChanged() throws {
        // v1 installed with the graph compressed one way; v2 compresses it again (other preset): other compressed bytes, same graph.
        let (p, part) = try staged()
        let v1 = region("1", [entry()])
        try p.accept(part: part, as: v1.files[0], region: "nc")
        try p.commit(v1)
        let other = RegionFile(role: .search, name: "s.sqlite", url: "s.sqlite", size: 100, sha256: String(repeating: "cd", count: 32),
                               encoding: .xz, compressedURL: "s.xz", compressedSize: 30, compressedSha256: String(repeating: "ef", count: 32))
        let v2 = region("2", [entry(xzSha: String(repeating: "11", count: 32), xzSize: 99_999), other])
        let plan = UpdatePlan.make(new: v2, installed: v1)
        XCTAssertEqual(plan.reuse.map(\.new.name), ["g.graph"])
        XCTAssertEqual(plan.fetchBytes, 30)                           // compressed bytes of the search file
        XCTAssertEqual(plan.reuseBytes, Self.plainSize)
        XCTAssertEqual(plan.totalBytes, Self.plainSize + 100)         // installed size
        XCTAssertEqual(p.stageReusable(plan, region: "nc"), ["g.graph"])
        XCTAssertEqual(v2.recording(reused: ["g.graph"]).update, UpdateSummary(reused: ["g.graph"], reusedBytes: Self.plainSize, downloadedBytes: 30))
        XCTAssertEqual(v2.fetchBytes(reusing: ["g.graph"]), 30)
        XCTAssertEqual(StagedDownload(region: v2, manifestURL: URL(string: "http://x/m.json")!, reused: ["g.graph"]).fetchBytes, 30)
    }
}
