// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MilestoneCelebration",
    defaultLocalization: "ru",
    platforms: [.iOS("27.0")],
    products: [.library(name: "MilestoneCelebration", targets: ["MilestoneCelebration"])],
    targets: [
        .target(name: "MilestoneCelebration", resources: [.process("Resources")]),
        .testTarget(name: "MilestoneCelebrationTests", dependencies: ["MilestoneCelebration"]),
    ]
)
