// swift-tools-version:5.10
import PackageDescription

// The microphone tap, in Objective-C: AVAudioEngine reports a bad input (format, route, no device) by raising an Objective-C
// exception, which Swift cannot catch and which would close the app. Apple platforms only, so it is not in the Linux CI loop.
let package = Package(
    name: "LowbridgeMic",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "LowbridgeMic", targets: ["LowbridgeMic"])],
    targets: [.target(name: "LowbridgeMic")]
)
