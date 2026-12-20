// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeStayPrices",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeStayPrices", targets: ["LowbridgeStayPrices"])],
    targets: [
        // Foundation only: no UIKit, SwiftUI, CoreLocation or network. Estimates are bundled, not live prices.
        .target(name: "LowbridgeStayPrices", resources: [.copy("Resources/stayprices.json")]),
        .testTarget(name: "LowbridgeStayPricesTests", dependencies: ["LowbridgeStayPrices"]),
    ]
)
