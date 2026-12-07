// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXIAP",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXIAP", targets: ["ChatXIAP"])
    ],
    dependencies: [
        .package(path: "../ChatXCore")
    ],
    targets: [
        .target(
            name: "ChatXIAP",
            dependencies: ["ChatXCore"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ChatXIAPTests",
            dependencies: ["ChatXIAP"]
        )
    ]
)
