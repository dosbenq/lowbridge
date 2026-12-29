// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeGuidance",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeGuidance", targets: ["LowbridgeGuidance"]),
               .executable(name: "lane-change-eval", targets: ["LaneChangeEval"]),  // LB-070
               .executable(name: "guidance-dump", targets: ["GuidanceDump"])],
    dependencies: [.package(path: "../../engine/swift/LowbridgeEngine")],  // Route and Maneuver types; the horizon for the "ahead" feed (LB-047)
    targets: [
        .target(name: "LowbridgeGuidance", dependencies: [.product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                           .product(name: "LowbridgeHorizon", package: "LowbridgeEngine")],
                resources: [.copy("Resources/speed-cameras.tsv")]),
        .executableTarget(name: "LaneChangeEval", dependencies: ["LowbridgeGuidance"]),
        .executableTarget(name: "GuidanceDump", dependencies: ["LowbridgeGuidance"]),  // what a driver reads and hears on a route
        .testTarget(name: "LowbridgeGuidanceTests", dependencies: ["LowbridgeGuidance"]),
    ]
)
