// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TrackpadGestures",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "TrackpadGestures", targets: ["TrackpadGestures"]),
    ],
    dependencies: [
        .package(path: "../GestureKit"),
    ],
    targets: [
        .executableTarget(
            name: "TrackpadGestures",
            dependencies: [
                .product(name: "GestureKit", package: "GestureKit"),
            ]
        ),
    ]
)
