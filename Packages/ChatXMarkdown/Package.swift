// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChatXMarkdown",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXMarkdown", targets: ["ChatXMarkdown"])
    ],
    targets: [
        .target(
            name: "ChatXMarkdown",
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "ChatXMarkdownTests",
            dependencies: ["ChatXMarkdown"]
        )
    ]
)
