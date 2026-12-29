// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PlayerKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "PlayerKit", targets: ["PlayerKit"]),
    ],
    dependencies: [
        .package(path: "../LayoutKit"),
        .package(path: "../GestureKit"),
    ],
    targets: [
        .target(
            name: "PlayerKit",
            dependencies: [
                .product(name: "LayoutKit", package: "LayoutKit"),
                .product(name: "GestureKit", package: "GestureKit"),
            ]
        ),
        // 命令行工具链不带 XCTest，用独立可执行程序做自测：swift run PlayerKitSelfTest
        .executableTarget(
            name: "PlayerKitSelfTest",
            dependencies: ["PlayerKit"],
            path: "Tests/PlayerKitSelfTest"
        ),
    ]
)
