// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PeriscopIQ",
    platforms: [
        .iOS(.v16),
        .tvOS(.v16),
        .macOS(.v13),
        .watchOS(.v9),
        .visionOS(.v1),
    ],
    products: [
        .library(
            name: "PeriscopIQ",
            targets: ["PeriscopIQ"]
        ),
    ],
    targets: [
        .target(
            name: "PeriscopIQ",
            path: "Sources/PeriscopIQ",
            resources: [
                .copy("PrivacyInfo.xcprivacy")
            ]
        ),
        .testTarget(
            name: "PeriscopIQTests",
            dependencies: ["PeriscopIQ"],
            path: "Tests/PeriscopIQTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
