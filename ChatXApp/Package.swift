// swift-tools-version: 6.0
//
// This is the App target's local package, used here as a self-contained
// executable for `swift build` smoke tests. The full iOS app target is built
// via Xcode using ChatX.xcodeproj (added in a follow-up step) with two
// build configurations: CN-Release and Global-Release.
//
// We define this package so that the entire 9-package skeleton can be
// validated end-to-end with `swift build` from the command line, without
// requiring the Xcode project to be opened first.

import PackageDescription

let package = Package(
    name: "ChatXApp",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "ChatXAppKit", targets: ["ChatXAppKit"])
    ],
    dependencies: [
        .package(path: "../Packages/ChatXCore"),
        .package(path: "../Packages/ChatXNetworking"),
        .package(path: "../Packages/ChatXStorage"),
        .package(path: "../Packages/ChatXAudio"),
        .package(path: "../Packages/ChatXCharacter"),
        .package(path: "../Packages/ChatXIAP"),
        .package(path: "../Packages/ChatXMarkdown"),
        .package(path: "../Packages/ChatXSSE"),
        .package(path: "../Packages/ChatXCompliance")
    ],
    targets: [
        .target(
            name: "ChatXAppKit",
            dependencies: [
                "ChatXCore", "ChatXNetworking", "ChatXStorage", "ChatXAudio",
                "ChatXCharacter", "ChatXIAP", "ChatXMarkdown", "ChatXSSE",
                "ChatXCompliance"
            ],
            swiftSettings: [
                .enableUpcomingFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "ChatXAppKitTests",
            dependencies: ["ChatXAppKit", "ChatXCore", "ChatXNetworking"]
        )
    ]
)
