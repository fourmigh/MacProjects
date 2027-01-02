// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TouchpadKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "TouchpadKit", targets: ["TouchpadKit"]),
    ],
    dependencies: [
        .package(path: "../LanLink"),
        .package(path: "../PlayerKit"),
        .package(path: "../GestureKit"),
    ],
    targets: [
        .target(
            name: "TouchpadKit",
            dependencies: [
                .product(name: "LanLink", package: "LanLink"),
                .product(name: "PlayerKit", package: "PlayerKit"),
                .product(name: "GestureKit", package: "GestureKit"),
            ]
        ),
        // 命令行工具链不带 XCTest，用独立可执行程序做自测：swift run TouchpadKitSelfTest
        .executableTarget(
            name: "TouchpadKitSelfTest",
            dependencies: [
                "TouchpadKit",
                .product(name: "LanLink", package: "LanLink"),
            ],
            path: "Tests/TouchpadKitSelfTest"
        ),
    ]
)
