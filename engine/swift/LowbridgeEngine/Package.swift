// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeEngine",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "LowbridgeEngine", targets: ["LowbridgeEngine"]),
        .executable(name: "lowbridge-route", targets: ["lowbridge-route"]),
    ],
    targets: [
        .target(name: "LowbridgeEngine"),
        .executableTarget(name: "lowbridge-route", dependencies: ["LowbridgeEngine"]),
        .testTarget(name: "LowbridgeEngineTests", dependencies: ["LowbridgeEngine"]),
    ]
)
