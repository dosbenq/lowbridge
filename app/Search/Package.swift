// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeSearch",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeSearch", targets: ["LowbridgeSearch"])],
    targets: [
        .target(name: "LowbridgeSearch"),  // uses the system SQLite3 (import SQLite3), no dependencies
        .executableTarget(name: "search-bench", dependencies: ["LowbridgeSearch"]),
        .testTarget(name: "LowbridgeSearchTests", dependencies: ["LowbridgeSearch"],
                    resources: [.copy("durham_queries.json"), .copy("stop_queries.json"),
                                .copy("restaurant_queries.json"), .copy("restaurant_places.json"),
                                .copy("overture_queries.json")]),
    ]
)
