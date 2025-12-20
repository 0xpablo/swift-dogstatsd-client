// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "swift-dogstatsd-client",
    platforms: [
        .macOS(.v10_15),
    ],
    products: [
        .library(
            name: "DogStatsdClient",
            targets: ["DogStatsdClient"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/0xpablo/swift-statsd-client.git", branch: "statsd-udp-transport"),
        .package(url: "https://github.com/apple/swift-metrics.git", "1.0.0"..<"3.0.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.0.0"),
    ],
    targets: [
        .target(
            name: "DogStatsdClient",
            dependencies: [
                .product(name: "StatsdClient", package: "swift-statsd-client"),
                .product(name: "CoreMetrics", package: "swift-metrics"),
                .product(name: "NIO", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
            ]
        ),
        .testTarget(
            name: "DogStatsdClientTests",
            dependencies: [
                "DogStatsdClient",
                .product(name: "CoreMetrics", package: "swift-metrics"),
                .product(name: "NIO", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
            ]
        ),
    ]
)
