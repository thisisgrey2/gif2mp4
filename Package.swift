// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "Gif2mp4",
    platforms: [
        .macOS(.v27),
    ],
    products: [
        .library(
            name: "Gif2mp4Kit",
            targets: ["Gif2mp4Kit"]
        ),
        .executable(
            name: "Gif2mp4",
            targets: ["Gif2mp4"]
        ),
        .executable(
            name: "Gif2mp4CLI",
            targets: ["Gif2mp4CLI"]
        ),
    ],
    targets: [
        .target(
            name: "Gif2mp4Kit"
        ),
        .executableTarget(
            name: "Gif2mp4",
            dependencies: ["Gif2mp4Kit"]
        ),
        .executableTarget(
            name: "Gif2mp4CLI",
            dependencies: ["Gif2mp4Kit"]
        ),
        .testTarget(
            name: "Gif2mp4Tests",
            dependencies: ["Gif2mp4Kit"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
