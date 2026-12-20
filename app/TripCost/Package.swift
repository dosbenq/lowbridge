// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeTripCost",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeTripCost", targets: ["LowbridgeTripCost"])],
    dependencies: [.package(path: "../StayPrices")],
    targets: [
        // Foundation only: pure functions, no network. All figures are estimates in USD.
        .target(name: "LowbridgeTripCost", dependencies: [.product(name: "LowbridgeStayPrices", package: "StayPrices")]),
        .testTarget(name: "LowbridgeTripCostTests", dependencies: ["LowbridgeTripCost"]),
    ]
)
