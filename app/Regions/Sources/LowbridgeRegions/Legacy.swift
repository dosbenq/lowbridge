import Foundation

/// Migration of the flat Documents files from before regions (#134). Pure decision in `LegacyMigration.plan`,
/// moves in `RegionPaths.migrateLegacy`.
///
/// Rules:
/// - No installed region and at least one flat map file (tiles, graph, search or terrain): move every flat file
///   (speed_factors.json too) into `Documents/regions/north-carolina/` and write `installed.json` there
///   (data_version "local", sha256 left empty: a migrated file is not re-hashed). Moves, never copies.
/// - An installed region holds the role: the flat file of that role is a duplicate and is deleted.
///   A flat file whose role no installed region has stays (the fallback in `RegionPaths.url` still serves it).
/// - Crash safe: files move into `regions/.migrating-<id>/`, which is renamed to `regions/<id>/` last. A leftover
///   `.migrating-<id>` is finished on the next launch (the plan counts it); with an installed region it is deleted.
public enum LegacyMigration {
    public static let regionID = "north-carolina"
    public static let regionName = "North Carolina"
    public static let bbox: [Double] = [-84.33, 33.84, -75.46, 36.59]
    public static let dataVersion = "local"  // always older than a manifest version, so an update is offered

    public enum Plan: Equatable, Sendable {
        case nothing
        /// Move `move` (legacy names in Documents) into the migrating folder, then publish `region` from it.
        case migrate(Region, move: [String])
        /// Delete the flat `flat` files, and the half-done migrating folder if `discardMigrating`.
        case remove(flat: [String], discardMigrating: Bool)
    }

    /// `flat`: legacy file name -> size for the flat files in Documents; `migrating`: the same for a leftover
    /// `.migrating-<id>` folder (nil when absent); `installedRoles`: roles an installed region has a file for;
    /// `hasInstalled`: any region is installed.
    public static func plan(flat: [String: Int64], migrating: [String: Int64]?, installedRoles: Set<FileRole>,
                            hasInstalled: Bool, dataVersion: String = dataVersion) -> Plan {
        if hasInstalled {
            let dup = FileRole.allCases.filter { installedRoles.contains($0) && flat[$0.legacyName] != nil }.map(\.legacyName)
            return dup.isEmpty && migrating == nil ? .nothing : .remove(flat: dup, discardMigrating: migrating != nil)
        }
        let present = FileRole.allCases.filter { flat[$0.legacyName] != nil || migrating?[$0.legacyName] != nil }
        guard present.contains(where: { $0 != .speeds }) else {
            return migrating == nil ? .nothing : .remove(flat: [], discardMigrating: true)
        }
        let files = present.map { RegionFile(role: $0, name: $0.legacyName, url: "", size: flat[$0.legacyName] ?? migrating?[$0.legacyName] ?? 0, sha256: "") }
        let region = Region(id: regionID, name: regionName, bbox: bbox, dataVersion: dataVersion, files: files)
        return .migrate(region, move: present.map(\.legacyName).filter { flat[$0] != nil })
    }
}

public enum LegacyOutcome: Equatable, Sendable {
    case none
    case migrated(id: String, files: Int, bytes: Int64)
    case removed(files: Int, bytes: Int64)
}

extension RegionPaths {
    public func migrating(_ id: String) -> URL { root.appending(path: ".migrating-" + id) }

    private func sizes(in dir: URL) -> [String: Int64]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        var out: [String: Int64] = [:]
        for n in names where FileRole.allCases.contains(where: { $0.legacyName == n }) {
            out[n] = ((try? FileManager.default.attributesOfItem(atPath: dir.appending(path: n).path))?[.size] as? Int).map(Int64.init) ?? 0
        }
        return out
    }

    /// Runs the flat-file migration (see `LegacyMigration`). Idempotent: a second call finds nothing to do.
    @discardableResult
    public func migrateLegacy(dataVersion: String = LegacyMigration.dataVersion) throws -> LegacyOutcome {
        let fm = FileManager.default, id = LegacyMigration.regionID
        let flat = sizes(in: documents) ?? [:]
        let staged = fm.fileExists(atPath: migrating(id).path) ? (sizes(in: migrating(id)) ?? [:]) : nil
        let ids = installedIDs()
        let roles = Set(ids.flatMap { i in (installed(i)?.files ?? []).filter { fm.fileExists(atPath: dir(i).appending(path: $0.name).path) }.map(\.role) })
        switch LegacyMigration.plan(flat: flat, migrating: staged, installedRoles: roles, hasInstalled: !ids.isEmpty, dataVersion: dataVersion) {
        case .nothing: return .none
        case .remove(let names, let discard):
            for n in names { try fm.removeItem(at: documents.appending(path: n)) }
            if discard { try fm.removeItem(at: migrating(id)) }
            return .removed(files: names.count, bytes: names.reduce(0) { $0 + (flat[$1] ?? 0) })
        case .migrate(let region, let move):
            try prepareRoot()  // regions/ is left out of backups (#147)
            try fm.createDirectory(at: migrating(id), withIntermediateDirectories: true)
            for n in move { try fm.moveItem(at: documents.appending(path: n), to: migrating(id).appending(path: n)) }
            try JSONEncoder().encode(region).write(to: migrating(id).appending(path: "installed.json"), options: .atomic)
            try fm.moveItem(at: migrating(id), to: dir(id))
            return .migrated(id: id, files: region.files.count, bytes: region.size)
        }
    }
}
