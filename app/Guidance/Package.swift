// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeGuidance",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeGuidance", targets: ["LowbridgeGuidance"]),
               .executable(name: "lane-change-eval", targets: ["LaneChangeEval"])],  // LB-070
    dependencies: [.package(path: "../../engine/swift/LowbridgeEngine")],  // Route and Maneuver types; the horizon for the "ahead" feed (LB-047)
    targets: [
        .target(name: "LowbridgeGuidance", dependencies: [.product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                           .product(name: "LowbridgeHorizon", package: "LowbridgeEngine")]),
        .executableTarget(name: "LaneChangeEval", dependencies: ["LowbridgeGuidance"]),
        .testTarget(name: "LowbridgeGuidanceTests", dependencies: ["LowbridgeGuidance"]),
    ]
)
