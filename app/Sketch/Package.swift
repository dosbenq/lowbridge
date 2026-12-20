// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeSketch",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeSketch", targets: ["LowbridgeSketch"])],
    targets: [
        .target(name: "LowbridgeSketch"),  // Foundation only: no UIKit, SwiftUI, CoreLocation or MapLibre
        .testTarget(name: "LowbridgeSketchTests", dependencies: ["LowbridgeSketch"]),
    ]
)
