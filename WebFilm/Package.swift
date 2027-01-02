// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WebFilm",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "WebFilm", targets: ["WebFilm"]),
    ],
    dependencies: [
        .package(path: "../PlayerKit"),
        .package(path: "../MovieDb"),
        .package(path: "../KeychainKit"),
        .package(path: "../LayoutKit"),
        .package(path: "../LanLink"),
        .package(path: "../GestureKit"),
        .package(path: "../TouchpadKit"),
    ],
    targets: [
        .executableTarget(
            name: "WebFilm",
            dependencies: [
                .product(name: "PlayerKit", package: "PlayerKit"),
                .product(name: "MovieDb", package: "MovieDb"),
                .product(name: "KeychainKit", package: "KeychainKit"),
                .product(name: "LayoutKit", package: "LayoutKit"),
                .product(name: "LanLink", package: "LanLink"),
                .product(name: "GestureKit", package: "GestureKit"),
                .product(name: "TouchpadKit", package: "TouchpadKit"),
            ]
        ),
    ]
)
