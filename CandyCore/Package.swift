// swift-tools-version:5.9
//
// Candy's platform-free logic (models, JSON mapping, pairing, prompts, demo data).
// The iOS app compiles these same sources directly; this package exists so the
// logic can be unit-tested with plain `swift test` on macOS or Linux.
import PackageDescription

let package = Package(
    name: "CandyCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "CandyCore", targets: ["CandyCore"])],
    targets: [
        .target(name: "CandyCore"),
        .testTarget(name: "CandyCoreTests", dependencies: ["CandyCore"]),
    ]
)
