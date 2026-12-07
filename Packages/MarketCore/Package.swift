// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MarketCore",
    platforms: [
        .iOS(.v17),
        .watchOS(.v10),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MarketCore",
            targets: ["MarketCore"]
        )
    ],
    targets: [
        .target(
            name: "MarketCore",
            resources: [
                .copy("Resources/Calendars")
            ]
        ),
        .testTarget(
            name: "MarketCoreTests",
            dependencies: ["MarketCore"]
        )
    ]
)
