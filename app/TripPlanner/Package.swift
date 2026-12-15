// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeTripPlanner",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeTripPlanner", targets: ["LowbridgeTripPlanner"])],
    dependencies: [.package(path: "../../engine/swift/LowbridgeEngine"), .package(path: "../Search"), .package(path: "../AlongRoute")],
    targets: [
        // Trip solver (LB-064): TripRequest (trip_request.md) in, Plan (trip_plan.md) out. Deterministic, no UIKit.
        .target(name: "LowbridgeTripPlanner", dependencies: [.product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                              .product(name: "LowbridgeSearch", package: "Search"),
                                                              .product(name: "LowbridgeAlongRoute", package: "AlongRoute")]),
        // Opt-in NC run over tests/voice/requests.jsonl with timings (release build).
        .executableTarget(name: "trip-plan-bench", dependencies: ["LowbridgeTripPlanner", .product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                                   .product(name: "LowbridgeSearch", package: "Search")]),
        .testTarget(name: "LowbridgeTripPlannerTests", dependencies: ["LowbridgeTripPlanner", .product(name: "LowbridgeEngine", package: "LowbridgeEngine"),
                                                                       .product(name: "LowbridgeSearch", package: "Search")],
                    resources: [.copy("Fixtures")]),
    ]
)
