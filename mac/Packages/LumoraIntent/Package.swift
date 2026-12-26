// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LumoraIntent",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LumoraIntent", targets: ["LumoraIntent"]),
        .executable(name: "lumora-eval", targets: ["lumora-eval"]),
    ],
    dependencies: [
        .package(path: "../LumoraCore"),
        .package(url: "https://github.com/anthropics/ClaudeForFoundationModels.git", from: "0.2.3"),
    ],
    targets: [
        .target(
            name: "LumoraIntent",
            dependencies: [
                "LumoraCore",
                .product(name: "ClaudeForFoundationModels", package: "ClaudeForFoundationModels"),
            ]
        ),
        // The test set: sentences, the songs they're said to, and what should come of them. Not part of the app.
        .target(name: "LumoraEvals", dependencies: ["LumoraIntent", "LumoraCore"], resources: [.copy("Resources")]),
        // Runs the test set against the offline rules (free) or Claude (counted, and capped).
        .executableTarget(
            name: "lumora-eval",
            dependencies: ["LumoraEvals", "LumoraIntent", "LumoraCore", .product(name: "ClaudeForFoundationModels", package: "ClaudeForFoundationModels")]
        ),
        // Offline: no network and no attestation. A fake transport replays recorded answers, and a loopback
        // server stands in for the API to check what the real transport sends.
        .testTarget(
            name: "LumoraIntentTests",
            dependencies: ["LumoraIntent", "LumoraEvals", "LumoraCore", .product(name: "GoldenRecorder", package: "LumoraCore")],
            resources: [.copy("Golden")]
        ),
        // Calls the real Claude API. Skipped unless LUMORA_LIVE=1; see the README for the credential it reads.
        .testTarget(
            name: "LumoraIntentLiveTests",
            dependencies: ["LumoraIntent"]
        ),
    ]
)
