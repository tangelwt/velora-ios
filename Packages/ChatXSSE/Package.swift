// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXSSE",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXSSE", targets: ["ChatXSSE"])
    ],
    targets: [
        .target(
            name: "ChatXSSE",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "ChatXSSETests",
            dependencies: ["ChatXSSE"]
        )
    ]
)
