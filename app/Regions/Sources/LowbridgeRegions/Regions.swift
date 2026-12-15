import CryptoKit
import Foundation

/// Pure logic of the region manager (LB-055): manifest format (docs/interfaces/regions.md), version compare,
/// download status and where the installed files live. No networking here; the app owns URLSession.

/// What a file is for. The app opens each role from the active region.
public enum FileRole: String, Codable, CaseIterable, Sendable {
    case tiles, graph, search, terrain

    /// The name the app used before regions existed: flat files in Documents (still read as a fallback).
    public var legacyName: String {
        switch self {
        case .tiles: "nc.pmtiles"
        case .graph: "north-carolina.graph"
        case .search: "north-carolina.search.sqlite"
        case .terrain: "terrain.pmtiles"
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
    public init(id: String, name: String, bbox: [Double], dataVersion: String, files: [RegionFile]) {
        self.id = id; self.name = name; self.bbox = bbox; self.dataVersion = dataVersion; self.files = files
    }
    enum CodingKeys: String, CodingKey { case id, name, bbox, dataVersion = "data_version", files }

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

    /// Writes installed.json into the staging folder and swaps it in for the region's folder (replacing an older version).
    public func install(_ region: Region) throws {
        let fm = FileManager.default
        try JSONEncoder().encode(region).write(to: staging(region.id).appending(path: "installed.json"))
        if fm.fileExists(atPath: dir(region.id).path) {
            _ = try fm.replaceItemAt(dir(region.id), withItemAt: staging(region.id))
        } else {
            try fm.moveItem(at: staging(region.id), to: dir(region.id))
        }
    }

    public func delete(_ id: String) throws {
        for u in [dir(id), staging(id)] where FileManager.default.fileExists(atPath: u.path) { try FileManager.default.removeItem(at: u) }
    }
}

/// SHA-256 of a file as lowercase hex, read in 4 MB pieces.
public func sha256Hex(of url: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: url)
    defer { try? h.close() }
    var hash = SHA256()
    while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { hash.update(data: d) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
