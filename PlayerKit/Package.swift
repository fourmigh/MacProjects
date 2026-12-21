// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PlayerKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "PlayerKit", targets: ["PlayerKit"]),
    ],
    targets: [
        .target(name: "PlayerKit"),
    ]
)
