// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXCore", targets: ["ChatXCore"])
    ],
    targets: [
        .target(
            name: "ChatXCore",
            resources: [.process("Resources")],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency"),
                .enableExperimentalFeature("AccessLevelOnImport")
            ]
        ),
        .testTarget(
            name: "ChatXCoreTests",
            dependencies: ["ChatXCore"]
        )
    ]
)
