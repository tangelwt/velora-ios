// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXStorage",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXStorage", targets: ["ChatXStorage"])
    ],
    dependencies: [
        .package(path: "../ChatXCore")
    ],
    targets: [
        .target(
            name: "ChatXStorage",
            dependencies: ["ChatXCore"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ChatXStorageTests",
            dependencies: ["ChatXStorage"]
        )
    ]
)
