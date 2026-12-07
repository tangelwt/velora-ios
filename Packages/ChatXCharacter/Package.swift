// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXCharacter",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXCharacter", targets: ["ChatXCharacter"])
    ],
    dependencies: [
        .package(path: "../ChatXCore")
    ],
    targets: [
        .target(
            name: "ChatXCharacter",
            dependencies: ["ChatXCore"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ChatXCharacterTests",
            dependencies: ["ChatXCharacter"]
        )
    ]
)
