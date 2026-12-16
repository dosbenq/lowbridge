// swift-tools-version:5.9
import PackageDescription

// The voice trip parser (LB-065, from the LB-061/080/088 spike): spoken sentence in, destination, stops and explicit times out
// (docs/interfaces/trip_request.md, narrow scope of issue 115). The rules (times, stop clean-up, phrase fixes, known brands)
// are Foundation-only and run in `swift test` on Linux and macOS. The Foundation Models call sits behind
// `#if canImport(FoundationModels)` in NarrowModel.swift. No dependency on the trip solver: the app turns the output
// JSON into a TripRequest.
let package = Package(
    name: "LowbridgeVoiceParser",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LowbridgeVoice", targets: ["LowbridgeVoice"])],
    targets: [
        .target(name: "LowbridgeVoice", path: "Sources/LowbridgeVoice"),
        .testTarget(name: "LowbridgeVoiceTests", dependencies: ["LowbridgeVoice"], path: "Tests/LowbridgeVoiceTests"),
    ]
)
