import Foundation

/// Per-file skip on update (#135): a file whose sha256 is the same in the installed version and the new manifest is
/// not downloaded again; the installed file is hard-linked into the staging folder. Pure planning here, the link
/// and its checks in `RegionPaths.stageReusable`. True binary deltas are a design note (docs/interfaces/regions.md).

/// What an update did not download, recorded in `installed.json` (`update`) and logged.
public struct UpdateSummary: Codable, Equatable, Sendable {
    public var reused: [String]       // file names taken from the previous version
    public var reusedBytes: Int64
    public var downloadedBytes: Int64
    public init(reused: [String], reusedBytes: Int64, downloadedBytes: Int64) {
        self.reused = reused; self.reusedBytes = reusedBytes; self.downloadedBytes = downloadedBytes
    }
}

public struct UpdatePlan: Equatable, Sendable {
    /// `new` can be taken from the installed file called `from`.
    public struct Reuse: Equatable, Sendable { public var new: RegionFile; public var from: String }
    public var reuse: [Reuse]
    public var fetch: [RegionFile]
    public var reuseBytes: Int64 { reuse.reduce(0) { $0 + $1.new.size } }
    /// Bytes to download: compressed sizes for compressed files (#183).
    public var fetchBytes: Int64 { fetch.reduce(0) { $0 + $1.transferSize } }
    /// Bytes of the region once installed (decompressed), reused and fetched files together.
    public var totalBytes: Int64 { reuseBytes + fetch.reduce(0) { $0 + $1.size } }

    /// A new file is reused when the installed version has a file with the same role, size and (non-empty) sha256.
    /// Migrated installs record no sha256 and so reuse nothing; nothing is trusted until `stageReusable` hashes the file.
    public static func make(new: Region, installed: Region?) -> UpdatePlan {
        var plan = UpdatePlan(reuse: [], fetch: [])
        for f in new.files {
            let old = installed?.files.first { $0.role == f.role && $0.size == f.size && !$0.sha256.isEmpty && $0.sha256.lowercased() == f.sha256.lowercased() }
            if let old { plan.reuse.append(Reuse(new: f, from: old.name)) } else { plan.fetch.append(f) }
        }
        return plan
    }
}

extension Region {
    /// Bytes still to download when `names` are taken from the installed version (compressed sizes where files are compressed).
    public func fetchBytes(reusing names: [String]) -> Int64 { files.filter { !names.contains($0.name) }.reduce(0) { $0 + $1.transferSize } }

    /// This region as installed by an update that took `names` from the previous version (unchanged when none).
    public func recording(reused names: [String]) -> Region {
        let names = files.map(\.name).filter(names.contains)
        guard !names.isEmpty else { return self }
        var r = self
        let bytes = files.filter { names.contains($0.name) }.reduce(0) { $0 + $1.size }
        r.update = UpdateSummary(reused: names, reusedBytes: bytes, downloadedBytes: fetchBytes(reusing: names))
        return r
    }
}

extension RegionPaths {
    /// Links each reusable file of `plan` from the installed folder into staging, after checking it against the new
    /// entry (size and sha256). A file that fails the check, is missing or cannot be linked is left for the download;
    /// the installed copy is never moved or changed, so cancelling or discarding the update cannot hurt it. A hard link
    /// (not a move) keeps the installed version complete until the swap and means no extra disk space; it falls back to
    /// a copy when linking is not possible. Returns the names now in staging that came from the installed version.
    @discardableResult
    public func stageReusable(_ plan: UpdatePlan, region id: String) -> [String] {
        let fm = FileManager.default
        try? fm.createDirectory(at: staging(id), withIntermediateDirectories: true)
        var names: [String] = []
        for r in plan.reuse {
            let src = dir(id).appending(path: r.from), dest = staging(id).appending(path: r.new.name)
            if fm.fileExists(atPath: dest.path) { names.append(r.new.name); continue }  // linked before a suspend or relaunch
            guard (try? verify(src, against: r.new)) != nil else { continue }
            do { try fm.linkItem(at: src, to: dest) } catch {
                guard (try? fm.copyItem(at: src, to: dest)) != nil else { try? fm.removeItem(at: dest); continue }
            }
            names.append(r.new.name)
        }
        return names
    }
}
