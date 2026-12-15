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
    public init(role: FileRole, name: String, url: String, size: Int64, sha256: String) {
        self.role = role; self.name = name; self.url = url; self.size = size; self.sha256 = sha256
    }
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

    /// Bytes to download, which is also the bytes installed.
    public var size: Int64 { files.reduce(0) { $0 + $1.size } }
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
                  r.files.allSatisfy({ plain($0.name) && $0.size > 0 && $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) })
            else { throw Invalid.badRegion(r.id) }
        }
        return m
    }

    private static func plain(_ s: String) -> Bool { !s.isEmpty && !s.hasPrefix(".") && !s.contains("/") && !s.contains("\\") }

    public static func url(of file: RegionFile, manifest: URL) -> URL? { URL(string: file.url, relativeTo: manifest)?.absoluteURL }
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

    /// Checks a downloaded file against its manifest entry (size, then sha256) and, only if it matches, keeps it
    /// in staging under its name. A mismatch deletes the file and throws; nothing else is touched, so files already
    /// verified stay for a resume.
    public func accept(part: URL, as file: RegionFile, region id: String) throws {
        let fm = FileManager.default
        do { try verify(part, against: file) } catch { try? fm.removeItem(at: part); throw error }
        let dest = staging(id).appending(path: file.name)
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: part, to: dest)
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
    public func downloadedBytes(_ id: String, reused: [String]) -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: staging(id), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { !["resume", "part"].contains($0.pathExtension) && $0.lastPathComponent != StagedDownload.fileName && !reused.contains($0.lastPathComponent) }
            .reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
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
    public var errorDescription: String? {
        switch self {
        case .missing(let n): "\(n): file is missing"
        case .size(let n), .checksum(let n): "\(n): size or checksum does not match the manifest"
        }
    }
}

/// Throws unless the file at `url` has exactly the size and sha256 the manifest entry promises.
public func verify(_ url: URL, against file: RegionFile) throws {
    guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else { throw VerifyFailure.missing(file.name) }
    guard Int64(size) == file.size else { throw VerifyFailure.size(file.name) }
    guard (try? sha256Hex(of: url)) == file.sha256 else { throw VerifyFailure.checksum(file.name) }
}

extension Transfer {
    /// The transfer as the list shows it after an error (resumable by downloading again).
    public static func failed(_ error: Error, done: Int64 = 0, total: Int64) -> Transfer {
        Transfer(.failed(error.localizedDescription), done: done, total: total)
    }
}
