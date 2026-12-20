// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MilestoneCelebration",
    platforms: [.iOS("27.0")],
    products: [.library(name: "MilestoneCelebration", targets: ["MilestoneCelebration"])],
    targets: [
        .target(name: "MilestoneCelebration"),
        .testTarget(name: "MilestoneCelebrationTests", dependencies: ["MilestoneCelebration"]),
    ]
)
