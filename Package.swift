// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Slate",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SlateCore", targets: ["SlateCore"]),
        .executable(name: "Slate", targets: ["SlateApp"])
    ],
    targets: [
        .target(
            name: "SlateCore",
            path: "Sources/SlateCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "SlateApp",
            dependencies: ["SlateCore"],
            path: "Sources/SlateApp",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "SlateCoreTests",
            dependencies: ["SlateCore"],
            path: "Tests/SlateCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
