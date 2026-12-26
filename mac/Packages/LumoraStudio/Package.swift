// swift-tools-version: 6.2
// Lumora's app model: main.ts without the page. It connects the song, Claude, the sound, the mic and the
// tunnel, and holds what the screen shows; the app target (mac/Lumora) draws it. See README.md.
import PackageDescription

let package = Package(
    name: "LumoraStudio",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LumoraStudio", targets: ["LumoraStudio"]),
        .executable(name: "lumora-measure", targets: ["lumora-measure"]),
    ],
    dependencies: [
        .package(path: "../LumoraCore"),
        .package(path: "../LumoraIntent"),
        .package(path: "../LumoraAudio"),
        .package(path: "../LumoraInput"),
        .package(path: "../LumoraVisuals"),
    ],
    targets: [
        .target(name: "LumoraStudio", dependencies: ["LumoraCore", "LumoraIntent", "LumoraAudio", "LumoraInput", "LumoraVisuals"]),
        // Renders a song offline and reports its loudness, peaks and balance. Not part of the app.
        .executableTarget(name: "lumora-measure", dependencies: ["LumoraStudio", "LumoraAudio", "LumoraCore"]),
        // Offline: the engine renders into memory, the mic and Claude are fakes, and time is driven by hand.
        .testTarget(name: "LumoraStudioTests", dependencies: ["LumoraStudio"]),
    ],
    swiftLanguageModes: [.v6]
)
