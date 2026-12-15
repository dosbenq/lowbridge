// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeAlongRoute",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeAlongRoute", targets: ["LowbridgeAlongRoute"])],
    dependencies: [.package(path: "../../engine/swift/LowbridgeEngine"), .package(path: "../Search")],
    targets: [
        // Stops along a route ranked by detour minutes (LB-063): search candidates in a corridor + the engine's detour search. No UIKit.
        .target(name: "LowbridgeAlongRoute", dependencies: [.product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                            .product(name: "LowbridgeSearch", package: "Search")]),
        .executableTarget(name: "along-route-bench", dependencies: ["LowbridgeAlongRoute", .product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                                     .product(name: "LowbridgeSearch", package: "Search")]),
        .testTarget(name: "LowbridgeAlongRouteTests", dependencies: ["LowbridgeAlongRoute", .product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                                      .product(name: "LowbridgeSearch", package: "Search")]),
    ]
)
