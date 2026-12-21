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
    targets: [
        .target(
            name: "LumoraAudio",
            resources: [.process("Resources")]
        ),
        // The demo song, kept out of the shipping library: used by the demo and the tests.
        .target(name: "LumoraAudioDemoSong", dependencies: ["LumoraAudio"]),
        .executableTarget(name: "lumora-audio-demo", dependencies: ["LumoraAudio", "LumoraAudioDemoSong"]),
        .testTarget(name: "LumoraAudioTests", dependencies: ["LumoraAudio", "LumoraAudioDemoSong"]),
    ],
    swiftLanguageModes: [.v6]
)
