// swift-tools-version:5.9
import PackageDescription

// LB-080: the deterministic, Foundation-only rules of the parser spike (explicit spoken times, stop clean-up),
// built and unit-tested on the Mac (`swift test`). The same files are compiled into the ParserSpike app: the
// Xcode project's synchronized `ParserSpike` folder contains `ParserSpike/Rules`.
let package = Package(
    name: "VoiceRules",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "VoiceRules", targets: ["VoiceRules"])],
    targets: [
        .target(name: "VoiceRules", path: "ParserSpike/Rules"),
        .testTarget(name: "VoiceRulesTests", dependencies: ["VoiceRules"], path: "Tests/VoiceRulesTests"),
    ]
)
