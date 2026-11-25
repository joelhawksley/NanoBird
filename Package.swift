// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BirdNETWatch",
    platforms: [.macOS(.v14), .watchOS(.v10)],
    products: [.library(name: "BirdCore", targets: ["BirdCore"])],
    targets: [
        .target(name: "BirdCore", path: "Sources/BirdCore"),
        .testTarget(name: "BirdCoreTests", dependencies: ["BirdCore"], path: "Tests/BirdCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
