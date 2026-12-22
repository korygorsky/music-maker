// swift-tools-version: 6.2
// Lumora's sound: the AVAudioEngine player, synth voices, sampled instruments and effects that replace
// src/audio/ (Tone.js + smplr) in the web app. See README.md for what each Tone.js piece became.
import PackageDescription

let package = Package(
    name: "LumoraAudio",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "LumoraAudio", targets: ["LumoraAudio"]),
        .executable(name: "lumora-audio-demo", targets: ["lumora-audio-demo"]),
    ],
    dependencies: [
        .package(path: "../LumoraCore"),
    ],
    targets: [
        .target(
            name: "LumoraAudio",
            dependencies: ["LumoraCore"],
            resources: [.process("Resources")]
        ),
        // The demo song, kept out of the shipping library: used by the demo and the tests.
        .target(name: "LumoraAudioDemoSong", dependencies: ["LumoraAudio", "LumoraCore"]),
        .executableTarget(name: "lumora-audio-demo", dependencies: ["LumoraAudio", "LumoraAudioDemoSong", "LumoraCore"]),
        .testTarget(name: "LumoraAudioTests", dependencies: ["LumoraAudio", "LumoraAudioDemoSong", "LumoraCore"]),
    ],
    swiftLanguageModes: [.v6]
)
