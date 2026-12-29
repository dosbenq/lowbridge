// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeWalk",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "LowbridgeWalk", targets: ["LowbridgeWalk"]),
        .executable(name: "lowbridge-walk", targets: ["lowbridge-walk"]),
    ],
    targets: [
        // Optimised in Debug too, like the engine (#182): decoding and searching at -Onone is many times slower.
        .target(name: "LowbridgeWalk", resources: [.copy("curbs.bin"), .copy("lots.bin")], swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(name: "lowbridge-walk", dependencies: ["LowbridgeWalk"]),
        .testTarget(name: "LowbridgeWalkTests", dependencies: ["LowbridgeWalk"]),
    ]
)
