// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeEngine",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "LowbridgeEngine", targets: ["LowbridgeEngine"]),
        .library(name: "LowbridgeHorizon", targets: ["LowbridgeHorizon"]),
        .executable(name: "lowbridge-route", targets: ["lowbridge-route"]),
        .executable(name: "lowbridge-horizon", targets: ["lowbridge-horizon"]),
    ],
    targets: [
        .target(name: "LowbridgeEngine"),
        .executableTarget(name: "lowbridge-route", dependencies: ["LowbridgeEngine"]),
        .target(name: "LowbridgeHorizon", dependencies: ["LowbridgeEngine"]),  // electronic horizon (LB-043)
        .executableTarget(name: "lowbridge-horizon", dependencies: ["LowbridgeEngine", "LowbridgeHorizon"]),
        .testTarget(name: "LowbridgeEngineTests", dependencies: ["LowbridgeEngine", "LowbridgeHorizon"],
                    exclude: ["Horizon"]),  // golden files, read by path
    ]
)
