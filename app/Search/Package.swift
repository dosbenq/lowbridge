// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeSearch",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeSearch", targets: ["LowbridgeSearch"])],
    dependencies: [.package(path: "../Regions")],  // ShardArchive: the PMTiles reader and disk cache the map and the graph cells use
    targets: [
        // uses the system SQLite3 (import SQLite3); us-places.sqlite is made by scripts/ww/build_gazetteer.py, landmarks.tsv by scripts/landmarks/build_landmarks.py and airport-gates.tsv by airport_gates.py
        .target(name: "LowbridgeSearch", dependencies: [.product(name: "LowbridgeRegions", package: "Regions")], resources: [.copy("us-places.sqlite"), .copy("address-sources.json"), .copy("ev-chargers.tsv"), .copy("landmarks.tsv"), .copy("airport-gates.tsv")]),
        .executableTarget(name: "search-bench", dependencies: ["LowbridgeSearch"]),
        .testTarget(name: "LowbridgeSearchTests", dependencies: ["LowbridgeSearch"],
                    resources: [.copy("durham_queries.json"), .copy("stop_queries.json"),
                                .copy("restaurant_queries.json"), .copy("restaurant_places.json"),
                                .copy("overture_queries.json"), .copy("us-set")]),
    ]
)
