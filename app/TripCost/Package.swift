// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeTripCost",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeTripCost", targets: ["LowbridgeTripCost"])],
    dependencies: [.package(path: "../StayPrices")],
    targets: [
        // Foundation only: pure functions, no network. All figures are estimates in USD.
        .target(name: "LowbridgeTripCost", dependencies: [.product(name: "LowbridgeStayPrices", package: "StayPrices")],
                resources: [.copy("Resources/us_states.json"), .copy("Resources/toll_rates.json")]),
        .testTarget(name: "LowbridgeTripCostTests", dependencies: ["LowbridgeTripCost"]),
    ]
)
