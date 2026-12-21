// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LumoraVisuals",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LumoraVisuals", targets: ["LumoraVisuals"]),
        .executable(name: "TunnelDemo", targets: ["TunnelDemo"]),
    ],
    targets: [
        .target(name: "LumoraVisuals"),
        .executableTarget(name: "TunnelDemo", dependencies: ["LumoraVisuals"]),
        .testTarget(name: "LumoraVisualsTests", dependencies: ["LumoraVisuals"]),
    ],
    swiftLanguageModes: [.v6]
)
