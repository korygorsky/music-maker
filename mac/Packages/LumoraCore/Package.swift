// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LumoraCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LumoraCore", targets: ["LumoraCore"]),
    ],
    targets: [
        .target(name: "LumoraCore"),
        .testTarget(
            name: "LumoraCoreTests",
            dependencies: ["LumoraCore"],
            resources: [.copy("Golden")]
        ),
    ]
)
