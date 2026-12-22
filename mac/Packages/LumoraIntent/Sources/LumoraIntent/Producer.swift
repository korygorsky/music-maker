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

/// A song command that went through, with the name of the song that's now open.
public enum SongEvent: Equatable, Sendable {
    case saved(name: String)
    case opened(name: String)
    case started(name: String)
}

@MainActor
public final class Producer {
    private let interpreter: IntentInterpreter
    private let session: Session
    private let document: SongDocument
    private let library: SongLibrary
    private var warnedOffline = false
    /// The sentence being handled, which the next one waits for.
    private var queue: Task<Turn, Never>?

    public init(interpreter: IntentInterpreter, session: Session, document: SongDocument, library: SongLibrary) {
        self.interpreter = interpreter
        self.session = session
        self.document = document
        self.library = library
    }

    /// Reads and applies a sentence. Sentences are taken one at a time, in order, each read against the song
    /// as the previous one left it.
    public func say(_ text: String) async -> Turn {
        let previous = queue
        let turn = Task { @MainActor in
            _ = await previous?.value
            return await self.handle(text)
        }
        queue = turn
        return await turn.value
    }

    private func handle(_ text: String) async -> Turn {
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
        if let command = interpretation.intent.songCommand {
            let result = run(command)
            answer = result.answer ?? answer
            songEvent = result.event
        }
        // Opening or starting a song replaces this one: a recording asked for in the same breath has no track left.
        let record = session.generation == generation ? applied.result.record : nil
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

    /// Carries out "save this as …", "load …", "new song". `answer` is what to show instead of Claude's reply when
    /// the command says something of its own.
    private func run(_ command: SongCommand) -> (answer: String?, event: SongEvent?) {
        switch command.action {
        case .save:
            switch document.save(command.name) {
            case .ok(let name): return (nil, .saved(name: name))
            case .failed(let error): return (error, nil)
            }
        case .load:
            guard let name = command.name else { return ("Which song?", nil) }
            guard let stored = library.find(named: name) else { return ("No song called “\(name)”", nil) }
            switch document.open(stored.id) {
            case .ok(let opened): return ("“\(opened)”", .opened(name: opened))
            case .failed(let error): return (error, nil)
            }
        case .new:
            document.startNew()
            return ("New song", .started(name: document.name))
        }
    }
}
