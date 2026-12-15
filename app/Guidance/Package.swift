// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeGuidance",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeGuidance", targets: ["LowbridgeGuidance"])],
    dependencies: [.package(path: "../../engine/swift/LowbridgeEngine")],  // Route and Maneuver types; the horizon for the "ahead" feed (LB-047)
    targets: [
        .target(name: "LowbridgeGuidance", dependencies: [.product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                           .product(name: "LowbridgeHorizon", package: "LowbridgeEngine")]),
        .testTarget(name: "LowbridgeGuidanceTests", dependencies: ["LowbridgeGuidance"]),
    ]
)
