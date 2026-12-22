// Lumora for the Mac: the web app (Tone.js, Three.js, the song model) in a window, with speech recognition
// done on this Mac by Apple's SpeechAnalyzer instead of the browser's cloud service.
import AppKit
import SwiftUI

@main
struct LumoraApp: App {
    var body: some Scene {
        Window("Lumora", id: "main") {
            WebShellView(shell: Lumora.shell)
                .frame(minWidth: 960, minHeight: 600)
                .ignoresSafeArea()
        }
        .windowStyle(.hiddenTitleBar)
        // Lumora is one window: always open it at launch, whatever state the last run ended in.
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
    }
}

/// The one web view and everything around it. Not kept in the App struct: SwiftUI may create that more than
/// once, which made a second, unseen page (with its own audio and speech session).
@MainActor
enum Lumora {
    static let options = LaunchOptions.parse(CommandLine.arguments)
    static let shell: Shell = {
        let shell = Shell(options: options)
        Spikes.runIfAsked(options, shell: shell)
        return shell
    }()
}

/// How this run was asked to start. Debug builds load the Vite dev server (so edits hot-reload);
/// release builds, or `--bundled`, load the web app copied into the app bundle (LocalServer.swift).
struct LaunchOptions {
    enum Source {
        case devServer(URL)
        case bundled
    }

    var source: Source
    /// Spike harnesses: each runs, writes its results as JSON to the given file, and quits.
    var echoTest: URL?
    var speechTest: URL?
    var probe: URL?
    var micCheck: URL?
    var listenCheck: URL?
    var voiceCheck: URL?
    var transcribeOut: URL?
    var transcribeFiles: [URL] = []

    static func parse(_ args: [String]) -> LaunchOptions {
        #if DEBUG
        var options = LaunchOptions(source: .devServer(URL(string: "http://localhost:5173")!))
        #else
        var options = LaunchOptions(source: .bundled)
        #endif
        var i = 1
        func next() -> String? {
            i += 1
            return i < args.count ? args[i] : nil
        }
        while i < args.count {
            switch args[i] {
            case "--dev-url": if let s = next(), let url = URL(string: s) { options.source = .devServer(url) }
            case "--bundled": options.source = .bundled
            case "--echo-test": options.echoTest = next().map { URL(fileURLWithPath: $0) }
            case "--speech-test": options.speechTest = next().map { URL(fileURLWithPath: $0) }
            case "--probe": options.probe = next().map { URL(fileURLWithPath: $0) }
            case "--voice-check": options.voiceCheck = next().map { URL(fileURLWithPath: $0) }
            case "--listen-check": options.listenCheck = next().map { URL(fileURLWithPath: $0) }
            case "--mic-check": options.micCheck = next().map { URL(fileURLWithPath: $0) }
            case "--transcribe":
                options.transcribeOut = next().map { URL(fileURLWithPath: $0) }
                while let file = next(), !file.hasPrefix("--") { options.transcribeFiles.append(URL(fileURLWithPath: file)) }
                i -= 1
            default: break // AppKit's own arguments (-NSDocumentRevisionsDebugMode and the like)
            }
            i += 1
        }
        return options
    }

}
