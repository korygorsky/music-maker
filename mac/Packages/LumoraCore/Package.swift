// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LumoraCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LumoraCore", targets: ["LumoraCore"]),
        // Test support for this package, LumoraInput and LumoraIntent. The app doesn't link it.
        .library(name: "GoldenRecorder", targets: ["GoldenRecorder"]),
    ],
    targets: [
        .target(name: "LumoraCore"),
        // Golden files as snapshots: LUMORA_RECORD=1 writes what the code computes over them.
        .target(name: "GoldenRecorder", dependencies: ["LumoraCore"]),
        .testTarget(
            name: "LumoraCoreTests",
            dependencies: ["LumoraCore", "GoldenRecorder"],
            resources: [.copy("Golden")]
        ),
    ]
)
