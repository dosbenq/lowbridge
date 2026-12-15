// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgePlaces",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgePlaces", targets: ["LowbridgePlaces"])],
    targets: [
        .target(name: "LowbridgePlaces"),  // Foundation only: no UIKit, SwiftUI or CoreLocation
        .testTarget(name: "LowbridgePlacesTests", dependencies: ["LowbridgePlaces"]),
    ]
)
