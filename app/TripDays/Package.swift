// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeTripDays",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeTripDays", targets: ["LowbridgeTripDays"])],
    targets: [
        .target(name: "LowbridgeTripDays"),  // Foundation only (PL-5)
        .testTarget(name: "LowbridgeTripDaysTests", dependencies: ["LowbridgeTripDays"]),
    ]
)
