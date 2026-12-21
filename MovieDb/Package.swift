// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MovieDb",
    platforms: [.macOS(.v12)],
    products: [
        .library(name: "MovieDb", targets: ["MovieDb"]),
    ],
    targets: [
        .target(name: "MovieDb"),
    ]
)
