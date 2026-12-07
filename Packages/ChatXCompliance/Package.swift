// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXCompliance",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXCompliance", targets: ["ChatXCompliance"])
    ],
    dependencies: [
        .package(path: "../ChatXCore")
    ],
    targets: [
        .target(
            name: "ChatXCompliance",
            dependencies: ["ChatXCore"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ChatXComplianceTests",
            dependencies: ["ChatXCompliance"]
        )
    ]
)
