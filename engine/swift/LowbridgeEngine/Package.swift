// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "LowbridgeEngine",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "LowbridgeEngine", targets: ["LowbridgeEngine"]),
        .library(name: "LowbridgeHorizon", targets: ["LowbridgeHorizon"]),
        .executable(name: "lowbridge-route", targets: ["lowbridge-route"]),
        .executable(name: "lowbridge-horizon", targets: ["lowbridge-horizon"]),
        .executable(name: "lowbridge-traffic", targets: ["lowbridge-traffic"]),  // LB-199: live-traffic measurement harness
        .executable(name: "lowbridge-cells", targets: ["lowbridge-cells"]),  // WW-7: routing from fetched graph cells, and the gate harness
    ],
    targets: [
        // The engine is optimised in Debug too (#182): at -Onone the route snap index took minutes to build on the 282 MB NC graph
        // (about 1-3 s in Release), so a Debug run of the app looked hung. unsafeFlags are accepted for local packages (the app
        // references this one by path). Debuggability of the engine's own code is the cost; breakpoints still work, locals may be optimised away.
        // To step through the engine, comment the next line out.
        .target(name: "LowbridgeEngine", resources: [.copy("Resources/timed_roads.txt")], swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(name: "lowbridge-route", dependencies: ["LowbridgeEngine"]),
        .executableTarget(name: "lowbridge-traffic", dependencies: ["LowbridgeEngine"]),
        .executableTarget(name: "lowbridge-cells", dependencies: ["LowbridgeEngine"]),
        .target(name: "LowbridgeHorizon", dependencies: ["LowbridgeEngine"]),  // electronic horizon (LB-043)
        .executableTarget(name: "lowbridge-horizon", dependencies: ["LowbridgeEngine", "LowbridgeHorizon"]),
        .testTarget(name: "LowbridgeEngineTests", dependencies: ["LowbridgeEngine", "LowbridgeHorizon"],
                    exclude: ["Horizon", "Cells"]),  // golden files and the Durham cells, read by path
    ]
)
