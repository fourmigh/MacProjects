// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LayoutKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "LayoutKit", targets: ["LayoutKit"]),
    ],
    targets: [
        .target(name: "LayoutKit"),
    ]
)
