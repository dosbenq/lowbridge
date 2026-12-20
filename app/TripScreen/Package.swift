// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LowbridgeTripScreen",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeTripScreen", targets: ["LowbridgeTripScreen"])],
    dependencies: [.package(path: "../TripModel"), .package(path: "../TripDays"), .package(path: "../TripCost"), .package(path: "../StayPrices")],
    targets: [
        // Foundation only (PL-8): the trip screen's view model. Trip in, day sections, map lines and cost bar out. No UIKit, SwiftUI or MapLibre.
        .target(name: "LowbridgeTripScreen", dependencies: [
            .product(name: "LowbridgeTripModel", package: "TripModel"),
            .product(name: "LowbridgeTripDays", package: "TripDays"),
            .product(name: "LowbridgeTripCost", package: "TripCost"),
            .product(name: "LowbridgeStayPrices", package: "StayPrices"),
        ]),
        .testTarget(name: "LowbridgeTripScreenTests", dependencies: ["LowbridgeTripScreen"]),
    ]
)
