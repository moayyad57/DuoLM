// swift-tools-version: 6.0
import PackageDescription

// Everything that does not need the phone: parsing, the agent loop, the API, Hugging Face, model files.
// Builds and tests on macOS and Linux with `swift test`.
let package = Package(
    name: "DuoCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "DuoCore", targets: ["DuoCore"])],
    targets: [
        .target(name: "DuoCore"),
        .testTarget(name: "DuoCoreTests", dependencies: ["DuoCore"]),
    ]
)
