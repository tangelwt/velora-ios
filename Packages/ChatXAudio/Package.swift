// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXAudio",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXAudio", targets: ["ChatXAudio"])
    ],
    targets: [
        .target(
            name: "ChatXAudio",
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ChatXAudioTests",
            dependencies: ["ChatXAudio"]
        )
    ]
)
