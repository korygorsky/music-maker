// `--report <file>`: writes what the app is doing, twice a second, so a run can be checked from outside
// without a person watching or listening.
import AppKit
import LumoraCore
import LumoraStudio
import LumoraVisuals

@MainActor
final class Report {
    private struct Snapshot: Encodable {
        var started, playing, windowVisible, active: Bool
        var step, notesDrawn: Int
        var energy: Double
        var status, answer, focus: String
        var framesPerSecond: Double?
        var stream: [String]
        var song: Song
    }

    var stats: TunnelStats?
    private let studio: Studio
    private let file: URL

    init(studio: Studio, file: URL) {
        self.studio = studio
        self.file = file
    }

    func start(window: NSWindow) {
        Task {
            while !Task.isCancelled {
                write(window)
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func write(_ window: NSWindow) {
        let playback = studio.playback
        let snapshot = Snapshot(
            started: studio.isStarted, playing: playback.engine.isPlaying,
            windowVisible: window.occlusionState.contains(.visible), active: NSApp.isActive,
            step: playback.engine.currentStep, notesDrawn: playback.notesDrawn, energy: playback.engine.energy,
            status: studio.status.text, answer: studio.status.answer?.text ?? "",
            focus: window.firstResponder.map { String(describing: type(of: $0)) } ?? "none",
            framesPerSecond: stats?.framesPerSecond,
            stream: studio.stream.entries.map { $0.tokens.map(\.text).joined() }, song: studio.session.song
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(snapshot).write(to: file, options: .atomic)
    }
}
