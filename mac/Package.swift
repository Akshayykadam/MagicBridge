// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacBridge",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MacBridgeCore",
            targets: ["MacBridgeCore"]
        ),
        .executable(
            name: "MacBridgeApp",
            targets: ["MacBridgeApp"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")
    ],
    targets: [
        .target(
            name: "MacBridgeCore",
            path: "Sources/MacBridgeCore"
        ),
        .executableTarget(
            name: "MacBridgeApp",
            dependencies: ["MacBridgeCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/MacBridgeApp",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(
            name: "MacBridgeCoreTests",
            dependencies: ["MacBridgeCore"],
            path: "Tests/MacBridgeCoreTests"
        )
    ]
)
