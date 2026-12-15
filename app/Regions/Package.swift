// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeRegions",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeRegions", targets: ["LowbridgeRegions"])],
    targets: [
        .target(name: "LowbridgeRegions"),  // Foundation and CryptoKit only
        .testTarget(name: "LowbridgeRegionsTests", dependencies: ["LowbridgeRegions"]),
    ]
)
