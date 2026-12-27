// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LanLink",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "LanLink", targets: ["LanLink"]),
    ],
    targets: [
        .target(name: "LanLink"),
        // 命令行工具链不带 XCTest，用独立可执行程序做自测：swift run LanLinkSelfTest
        .executableTarget(
            name: "LanLinkSelfTest",
            dependencies: ["LanLink"],
            path: "Tests/LanLinkSelfTest"
        ),
    ]
)
