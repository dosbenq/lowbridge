// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeTripModel",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeTripModel", targets: ["LowbridgeTripModel"])],
    targets: [
        .target(name: "LowbridgeTripModel"),  // Foundation only: no UIKit, SwiftUI, CoreLocation or MapLibre
        .testTarget(name: "LowbridgeTripModelTests", dependencies: ["LowbridgeTripModel"]),
    ]
)
