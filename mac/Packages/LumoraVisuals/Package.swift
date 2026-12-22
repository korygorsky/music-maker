// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LumoraVisuals",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LumoraVisuals", targets: ["LumoraVisuals"]),
        .executable(name: "TunnelDemo", targets: ["TunnelDemo"]),
    ],
    dependencies: [
        .package(path: "../LumoraCore"),
    ],
    targets: [
        .target(name: "LumoraVisuals", dependencies: ["LumoraCore"]),
        .executableTarget(name: "TunnelDemo", dependencies: ["LumoraVisuals", "LumoraCore"]),
        .testTarget(name: "LumoraVisualsTests", dependencies: ["LumoraVisuals", "LumoraCore"]),
    ],
    swiftLanguageModes: [.v6]
)
