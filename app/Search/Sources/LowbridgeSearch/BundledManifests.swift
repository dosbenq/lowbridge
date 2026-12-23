import Foundation

/// The manifests of the data versions this build uses (scripts/ww/bundle_manifests.py), so that a first search fetches data at once. nil for any other version.
public enum BundledManifests {
    public static func search(_ version: String) -> Data? { data("search-\(version)") }
    public static func addresses(_ version: String) -> Data? { data("addresses-\(version)") }
    private static func data(_ name: String) -> Data? {
        Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "manifests").flatMap { try? Data(contentsOf: $0) }
    }
}
