// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXNetworking",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXNetworking", targets: ["ChatXNetworking"])
    ],
    dependencies: [
        .package(path: "../ChatXCore"),
        .package(path: "../ChatXSSE")
    ],
    targets: [
        .target(
            name: "ChatXNetworking",
            dependencies: ["ChatXCore", "ChatXSSE"],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ChatXNetworkingTests",
            dependencies: ["ChatXNetworking"]
        )
    ]
)
