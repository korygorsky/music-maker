// One spoken sentence, start to finish (the web app's handle() and runSongCommand() in src/main.ts, minus the
// screen): read it, apply it to the session, carry out a save/open/new, and say what to show. The app's UI
// renders the Turn; nothing here draws.

import Foundation
import LumoraCore

/// What one sentence did, for the screen.
public struct Turn: Sendable {
    public enum Outcome: Sendable {
        /// The edits went in. `before` is the song they were applied to, for describing them.
        case applied(ApplyResult, before: Song)
        /// Another song was opened while Claude was thinking: these edits were meant for the old one.
        case skipped
    }

    public var said: String
    public var interpretation: Interpretation
    public var outcome: Outcome
    /// The status line's answer: Claude's reply, or what a song command says instead ("No song called …").
    public var answer: String
    /// The save, open or new song the sentence asked for, once it was carried out (nil when it failed).
    public var songEvent: SongEvent?
    /// Shown once, the first time Claude is unavailable: "Claude unavailable (…). Using offline rules."
    public var notice: String?
    /// A take to record now. Nil when none was asked for, or when the sentence also opened or started a song.
    public var record: RecordRequest?
}

@MainActor
public final class Producer {
    private let interpreter: IntentInterpreter
    private let session: Session
    private let document: SongDocument
    private let library: SongLibrary
    /// Saving, opening and starting songs, for the app's own buttons too.
    public let songs: SongCommands
    private var warnedOffline = false

    public init(interpreter: IntentInterpreter, session: Session, document: SongDocument, library: SongLibrary) {
        self.interpreter = interpreter
        self.session = session
        self.document = document
        self.library = library
        songs = SongCommands(document: document, library: library)
    }

    /// Reads and applies a sentence. Wait for each turn before the next: a sentence is read against the song as
    /// the one before it left it, and the app shows them in that order too.
    public func say(_ text: String) async -> Turn {
        let generation = session.generation
        let context = SpeechContext(
            song: session.song,
            takes: session.takes,
            recent: session.recent,
            lastTrackId: session.lastTrackId,
            library: library.view(current: document.name)
        )
        let interpretation = await interpreter.interpret(text, context: context)

        guard session.generation == generation else {
            // Another song was opened while Claude was thinking: these edits were meant for the old one.
            return Turn(said: text, interpretation: interpretation, outcome: .skipped, answer: "", songEvent: nil, notice: nil, record: nil)
        }
        var notice: String?
        if let problem = interpretation.problem, !warnedOffline {
            warnedOffline = true
            notice = "Claude unavailable (\(problem)). Using offline rules."
        }

        let applied = session.apply(said: text, intent: interpretation.intent)
        var answer = interpretation.intent.reply
        var songEvent: SongEvent?
        var record = applied.result.record
        if let command = interpretation.intent.songCommand, command.action.isHistory {
            answer = stepThroughHistory(command)
            record = nil
        } else if let command = interpretation.intent.songCommand {
            let outcome = songs.run(command)
            answer = outcome.answer ?? answer
            songEvent = outcome.event
            // Opening or starting a song replaces this one: a recording asked for in the same breath has no track
            // left. If it couldn't be opened or started, the recording was still meant for it, not for this song.
            if session.generation != generation || (command.action != .save && outcome.event == nil) { record = nil }
        }
        return Turn(
            said: text,
            interpretation: interpretation,
            outcome: .applied(applied.result, before: applied.before),
            answer: answer,
            songEvent: songEvent,
            notice: notice,
            record: record
        )
    }

    /// Carries out "undo", "redo" and "go back to before …", and says what it did in the words that made the change.
    private func stepThroughHistory(_ command: SongCommand) -> String {
        let took = { (change: String?) in change.map { "Took back “\($0)”" } ?? "Nothing to take back" }
        switch command.action {
        case .redo:
            return session.redo().map { "Put back “\($0)”" } ?? "Nothing to put back"
        case .back:
            guard let words = command.name, !words.isEmpty else { return took(session.undo()) }
            return session.goBack(before: words).map { "Back to before “\($0)”" } ?? "I can't find “\(words)” in what we've done"
        default:
            return took(session.undo())
        }
    }

}
