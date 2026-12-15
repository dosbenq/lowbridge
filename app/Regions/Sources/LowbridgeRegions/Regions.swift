import CryptoKit
import Foundation

/// Pure logic of the region manager (LB-055): manifest format (docs/interfaces/regions.md), version compare,
/// download status and where the installed files live. No networking here; the app owns URLSession.

/// What a file is for. The app opens each role from the active region.
public enum FileRole: String, Codable, CaseIterable, Sendable {
    case tiles, graph, search, terrain
    /// Learned travel-time factors (LB-023): small, optional, not part of a downloaded region today.
    case speeds

    /// The name the app used before regions existed: flat files in Documents (still read as a fallback).
    public var legacyName: String {
        switch self {
        case .tiles: "nc.pmtiles"
        case .graph: "north-carolina.graph"
        case .search: "north-carolina.search.sqlite"
        case .terrain: "terrain.pmtiles"
        case .speeds: "speed_factors.json"
        }
    }
}

public struct RegionFile: Codable, Equatable, Sendable {
    public var role: FileRole
    public var name: String    // file name inside the region folder
    public var url: String     // absolute, or relative to the manifest URL
    public var size: Int64
    public var sha256: String  // lowercase hex
    /// Optional compressed variant (#183, manifest minor 1). `size` and `sha256` always describe the decompressed file
    /// that ends up on the device; these describe what is fetched. `url` stays the uncompressed file for older apps.
    public var encoding: FileEncoding?
    public var compressedURL: String?
    public var compressedSize: Int64?
    public var compressedSha256: String?
    public init(role: FileRole, name: String, url: String, size: Int64, sha256: String,
                encoding: FileEncoding? = nil, compressedURL: String? = nil, compressedSize: Int64? = nil, compressedSha256: String? = nil) {
        self.role = role; self.name = name; self.url = url; self.size = size; self.sha256 = sha256
        self.encoding = encoding; self.compressedURL = compressedURL; self.compressedSize = compressedSize; self.compressedSha256 = compressedSha256
    }
    enum CodingKeys: String, CodingKey {
        case role, name, url, size, sha256, encoding
        case compressedURL = "compressed_url", compressedSize = "compressed_size", compressedSha256 = "compressed_sha256"
    }

    /// An `encoding` this app does not know (a codec added after this build) is ignored with its `compressed_*` fields:
    /// `url` always serves the uncompressed file, so the file is fetched the plain way.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decode(FileRole.self, forKey: .role)
        name = try c.decode(String.self, forKey: .name)
        url = try c.decode(String.self, forKey: .url)
        size = try c.decode(Int64.self, forKey: .size)
        sha256 = try c.decode(String.self, forKey: .sha256)
        encoding = try c.decodeIfPresent(String.self, forKey: .encoding).flatMap(FileEncoding.init(rawValue:))
        if encoding != nil {
            compressedURL = try c.decodeIfPresent(String.self, forKey: .compressedURL)
            compressedSize = try c.decodeIfPresent(Int64.self, forKey: .compressedSize)
            compressedSha256 = try c.decodeIfPresent(String.self, forKey: .compressedSha256)
        }
    }

    public var isCompressed: Bool { encoding != nil }
    /// Bytes the app fetches for this file: the compressed size when it fetches the compressed variant, else `size`.
    public var transferSize: Int64 { encoding == nil ? size : (compressedSize ?? size) }
    /// The URL string to fetch (relative to the manifest, or absolute).
    public var transferURL: String { encoding == nil ? url : (compressedURL ?? url) }
}

public struct Region: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var bbox: [Double]       // west, south, east, north (degrees)
    public var dataVersion: String  // dotted numbers, e.g. "2026.12.15"
    public var files: [RegionFile]
    /// Only in `installed.json`, never in a manifest: what the update that installed this version did not download (#135).
    public var update: UpdateSummary?
    public init(id: String, name: String, bbox: [Double], dataVersion: String, files: [RegionFile], update: UpdateSummary? = nil) {
        self.id = id; self.name = name; self.bbox = bbox; self.dataVersion = dataVersion; self.files = files; self.update = update
    }
    enum CodingKeys: String, CodingKey { case id, name, bbox, dataVersion = "data_version", files, update }

    /// Bytes installed on the device (decompressed sizes).
    public var size: Int64 { files.reduce(0) { $0 + $1.size } }
    /// Bytes to download: the compressed size of compressed files, else the file size (equal to `size` for an uncompressed region).
    public var downloadSize: Int64 { files.reduce(0) { $0 + $1.transferSize } }
    public func file(_ role: FileRole) -> RegionFile? { files.first { $0.role == role } }
}

public struct RegionManifest: Codable, Equatable, Sendable {
    public static let format = "lowbridge-regions"
    public var format = Self.format
    public var version = 1
    public var regions: [Region]
    public init(regions: [Region]) { self.regions = regions }

    public enum Invalid: Error, Equatable { case notAManifest, unsupportedVersion(Int), badRegion(String) }

    /// Parses and checks a manifest: ids and file names become paths, so they must be plain names.
    public static func decode(_ data: Data) throws -> RegionManifest {
        let m = try JSONDecoder().decode(RegionManifest.self, from: data)
        guard m.format == format else { throw Invalid.notAManifest }
        guard m.version == 1 else { throw Invalid.unsupportedVersion(m.version) }
        for r in m.regions {
            guard plain(r.id), r.bbox.count == 4, !r.files.isEmpty, Set(r.files.map(\.name)).count == r.files.count,
                  r.files.allSatisfy({ plain($0.name) && $0.size > 0 && hex64($0.sha256) && validVariant($0) })
            else { throw Invalid.badRegion(r.id) }
        }
        return m
    }

    private static func hex64(_ s: String) -> Bool { s.count == 64 && s.allSatisfy(\.isHexDigit) }

    /// A compressed variant needs all three of its fields; without `encoding` the compressed fields are ignored.
    private static func validVariant(_ f: RegionFile) -> Bool {
        guard f.encoding != nil else { return true }
        guard let u = f.compressedURL, !u.isEmpty, let n = f.compressedSize, n > 0, let h = f.compressedSha256 else { return false }
        return hex64(h)
    }

    private static func plain(_ s: String) -> Bool { !s.isEmpty && !s.hasPrefix(".") && !s.contains("/") && !s.contains("\\") }

    /// Where the app fetches `file` from: the compressed variant when the entry has one, else `url`.
    public static func url(of file: RegionFile, manifest: URL) -> URL? { URL(string: file.transferURL, relativeTo: manifest)?.absoluteURL }
}

/// Compares dotted numeric versions ("2026.12.15" < "2026.12.15.1" < "2027"); a missing part counts as 0.
public func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
        let (p, q) = (i < x.count ? x[i] : 0, i < y.count ? y[i] : 0)
        if p != q { return p < q ? .orderedAscending : .orderedDescending }
    }
    return .orderedSame
}

/// A download in progress, paused (cancelled with resume data kept), verifying or failed (also resumable).
public struct Transfer: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case downloading, paused, verifying, failed(String) }
    public var phase: Phase
    public var done: Int64, total: Int64
    public init(_ phase: Phase, done: Int64, total: Int64) { self.phase = phase; self.done = done; self.total = total }
    public var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
}

public enum RegionStatus: Equatable, Sendable {
    case notInstalled, installed
    case updateAvailable(installed: String)
    case transfer(Transfer)

    /// `available`: the manifest entry (nil when no manifest is loaded); `installed`: the copy on disk.
    public static func of(available: Region?, installed: Region?, transfer: Transfer?) -> RegionStatus {
        if let transfer { return .transfer(transfer) }
        guard let installed else { return .notInstalled }
        if let available, compareVersions(installed.dataVersion, available.dataVersion) == .orderedAscending {
            return .updateAvailable(installed: installed.dataVersion)
        }
        return .installed
    }
}

/// Documents/regions/<id>/ holds a region's files and `installed.json` (the manifest entry it was installed from).
/// Downloads are assembled in Documents/regions/.staging-<id>/ and swapped in as a whole.
public struct RegionPaths: Sendable {
    public let documents: URL
    public init(documents: URL) { self.documents = documents }

    var root: URL { documents.appending(path: "regions") }
    public func dir(_ id: String) -> URL { root.appending(path: id) }
    public func staging(_ id: String) -> URL { root.appending(path: ".staging-" + id) }

    public func installed(_ id: String) -> Region? {
        (try? Data(contentsOf: dir(id).appending(path: "installed.json"))).flatMap { try? JSONDecoder().decode(Region.self, from: $0) }
    }

    public func installedIDs() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && installed($0) != nil }.sorted()
    }

    /// Ids with an unfinished download (some verified files, resume data, or both) left in staging.
    public func stagedIDs() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix(".staging-") }.map { String($0.dropFirst(9)) }.sorted()
    }

    /// The file the app should open for `role`: the active region's, else any installed region's,
    /// else the flat file in Documents from before regions (so existing installs keep working).
    public func url(_ role: FileRole, active: String?) -> URL {
        for id in [active].compactMap({ $0 }) + installedIDs() {
            if let f = installed(id)?.file(role) {
                let u = dir(id).appending(path: f.name)
                if FileManager.default.fileExists(atPath: u.path) { return u }
            }
        }
        return documents.appending(path: role.legacyName)
    }

    /// Creates `Documents/regions` and marks it excluded from iCloud and computer backups (#147). Regions are
    /// large and can be downloaded again, and the flag on the folder covers everything inside it, staging included.
    public func prepareRoot() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        var u = root
        try u.setResourceValues(v)
    }

    /// Writes installed.json into the staging folder and swaps it in for the region's folder (replacing an older version).
    public func install(_ region: Region) throws {
        let fm = FileManager.default
        try? prepareRoot()
        try JSONEncoder().encode(region).write(to: staging(region.id).appending(path: "installed.json"))
        if fm.fileExists(atPath: dir(region.id).path) {
            _ = try fm.replaceItemAt(dir(region.id), withItemAt: staging(region.id))
        } else {
            try fm.moveItem(at: staging(region.id), to: dir(region.id))
        }
    }

    /// Checks a downloaded file against its manifest entry and, only if it matches, keeps it in staging under its name.
    /// A compressed entry (#183): `part` holds the compressed bytes; their size and sha256 are checked (cheap, and it tells
    /// a damaged transfer from a bad file), the stream is decoded into `<name>.dec` in 1 MB pieces, and the result is
    /// checked against `size` and `sha256` like any other file. A mismatch deletes the files made from this download
    /// and throws; nothing else is touched, so files already verified stay for a resume.
    public func accept(part: URL, as file: RegionFile, region id: String) throws {
        let fm = FileManager.default
        var ready = part
        let dec = part.deletingLastPathComponent().appending(path: file.name + ".dec")
        defer { try? fm.removeItem(at: dec) }
        do {
            if let encoding = file.encoding {
                try verify(part, size: file.transferSize, sha256: file.compressedSha256 ?? "", name: file.name)
                do { try StreamDecoder.decodeFile(part, to: dec, encoding: encoding) } catch { throw VerifyFailure.decode(file.name, error.localizedDescription) }
                ready = dec
            }
            try verify(ready, against: file)
        } catch { try? fm.removeItem(at: part); throw error }
        let dest = staging(id).appending(path: file.name)
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: ready, to: dest)
        if ready != part { try? fm.removeItem(at: part) }
    }

    /// Checks every file in staging against `region` (a staged file can be left over from an older manifest) and
    /// drops stray files. If any check fails the whole staging folder is removed and the error thrown; the installed
    /// copy, if any, is never touched. Hashing takes seconds, so callers run this before they close anything.
    public func verifyStaged(_ region: Region) throws {
        let fm = FileManager.default
        do {
            for file in region.files { try verify(staging(region.id).appending(path: file.name), against: file) }
            let names = Set(region.files.map(\.name))
            for n in (try? fm.contentsOfDirectory(atPath: staging(region.id).path)) ?? [] where !names.contains(n) {
                try fm.removeItem(at: staging(region.id).appending(path: n))
            }
        } catch {
            try? fm.removeItem(at: staging(region.id))
            throw error
        }
    }

    /// Installs a fully downloaded region: `verifyStaged`, then the swap.
    public func commit(_ region: Region) throws {
        try verifyStaged(region)
        try install(region)
    }

    /// What a download needs to carry on after the app was suspended or relaunched: the region being fetched and the
    /// manifest URL its files are relative to (a `-regionManifestURL` launch argument is gone after a system relaunch).
    /// Kept in the staging folder, which `verifyStaged` clears of strays, so it never reaches the installed folder.
    public func saveStaged(_ download: StagedDownload) throws {
        try FileManager.default.createDirectory(at: staging(download.region.id), withIntermediateDirectories: true)
        try JSONEncoder().encode(download).write(to: staging(download.region.id).appending(path: StagedDownload.fileName))
    }

    public func stagedDownload(_ id: String) -> StagedDownload? {
        (try? Data(contentsOf: staging(id).appending(path: StagedDownload.fileName))).flatMap { try? JSONDecoder().decode(StagedDownload.self, from: $0) }
    }

    /// Bytes of finished files in staging that were downloaded (reused files are links to the installed ones and do not count).
    /// With `region`, a finished compressed file counts as the compressed bytes that were fetched, not its decompressed size (#183).
    public func downloadedBytes(_ id: String, reused: [String], region: Region? = nil) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: staging(id), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { !["resume", "part", "dec"].contains($0.pathExtension) && $0.lastPathComponent != StagedDownload.fileName && !reused.contains($0.lastPathComponent) }
            .reduce(0) { sum, u in
                if let f = region?.files.first(where: { $0.name == u.lastPathComponent }), f.isCompressed { return sum + f.transferSize }
                return sum + Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
    }

    public func delete(_ id: String) throws {
        for u in [dir(id), staging(id)] where FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
    }
}

/// The record kept in a staging folder for a download in progress (see `RegionPaths.saveStaged`).
public struct StagedDownload: Codable, Equatable, Sendable {
    public static let fileName = ".download.json"
    public var region: Region
    public var manifestURL: URL
    /// Names of the files linked from the installed version instead of downloaded (#135); absent in older records.
    public var reused: [String]?
    public init(region: Region, manifestURL: URL, reused: [String]? = nil) { self.region = region; self.manifestURL = manifestURL; self.reused = reused }

    /// Bytes this download has to fetch: the region without the reused files.
    public var fetchBytes: Int64 { region.fetchBytes(reusing: reused ?? []) }
}

/// SHA-256 of a file as lowercase hex, read in 4 MB pieces.
public func sha256Hex(of url: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    var hash = SHA256()
    while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { hash.update(data: d) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

/// Why a downloaded file was refused.
public enum VerifyFailure: Error, Equatable, LocalizedError {
    case missing(String), size(String), checksum(String)
    /// A compressed download that could not be decompressed (#183): file name and the decoder's reason.
    case decode(String, String)
    public var errorDescription: String? {
        switch self {
        case .decode(let n, let why): "\(n): \(why)"
        case .missing(let n): "\(n): file is missing"
        case .size(let n), .checksum(let n): "\(n): size or checksum does not match the manifest"
        }
    }
}

/// Throws unless the file at `url` has exactly the size and sha256 the manifest entry promises.
public func verify(_ url: URL, against file: RegionFile) throws {
    try verify(url, size: file.size, sha256: file.sha256, name: file.name)
}

func verify(_ url: URL, size want: Int64, sha256: String, name: String) throws {
    guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else { throw VerifyFailure.missing(name) }
    guard Int64(size) == want else { throw VerifyFailure.size(name) }
    guard (try? sha256Hex(of: url)) == sha256 else { throw VerifyFailure.checksum(name) }
}

extension Transfer {
    /// The transfer as the list shows it after an error (resumable by downloading again).
    public static func failed(_ error: Error, done: Int64 = 0, total: Int64) -> Transfer {
        Transfer(.failed(error.localizedDescription), done: done, total: total)
    }
}
