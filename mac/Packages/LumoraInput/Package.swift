// swift-tools-version: 6.2
// Lumora's ears: the microphone, the sung-pitch tracker, the melody recorder and speech recognition that
// replace src/input/ (microphone.ts, pitch.ts, recorder.ts, speech.ts) in the web app. See README.md.
import PackageDescription

let package = Package(
    name: "LumoraInput",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LumoraInput", targets: ["LumoraInput"]),
        .executable(name: "lumora-input-check", targets: ["lumora-input-check"]),
    ],
    dependencies: [
        .package(path: "../LumoraCore"),
    ],
    targets: [
        .target(name: "LumoraInput", dependencies: ["LumoraCore"]),
        // A silent live check at the Mac: sing into the mic, see the notes it heard. Plays nothing.
        .executableTarget(name: "lumora-input-check", dependencies: ["LumoraInput", "LumoraCore"]),
        .testTarget(
            name: "LumoraInputTests",
            dependencies: ["LumoraInput", "LumoraCore", .product(name: "GoldenRecorder", package: "LumoraCore")],
            resources: [.copy("Golden"), .copy("Audio")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
