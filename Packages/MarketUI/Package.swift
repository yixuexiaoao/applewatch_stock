// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MarketUI",
    platforms: [
        .iOS(.v17),
        .watchOS(.v10),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MarketUI",
            targets: ["MarketUI"]
        )
    ],
    dependencies: [
        .package(path: "../MarketCore")
    ],
    targets: [
        .target(
            name: "MarketUI",
            dependencies: [
                .product(name: "MarketCore", package: "MarketCore")
            ]
        ),
        .testTarget(
            name: "MarketUITests",
            dependencies: [
                "MarketUI",
                .product(name: "MarketCore", package: "MarketCore")
            ]
        )
    ]
)
