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
    /// What the sentence did to the song, each change in plain words with its real term. Empty when it changed
    /// nothing, or swapped the song for another.
    public var changes: [NamedChange] = []
    /// Shown once, the first time Claude is unavailable: "Claude unavailable (…). Using offline rules."
    public var notice: String?
    /// A take to record now. Nil when none was asked for, or when the sentence also opened or started a song.
    public var record: RecordRequest?
    /// The song was asked for as a file: the app renders and writes it, and says where it went.
    public var exports = false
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
            library: library.view(current: document.name),
            isTrying: session.trying != nil,
            pointed: session.pointed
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

        let intent = interpretation.intent
        var answer = intent.reply
        var songEvent: SongEvent?
        let applied: (result: ApplyResult, before: Song)
        var record: RecordRequest?
        let songBefore = session.song
        if let own = interpretation.own {
            // Like taking a change back, it is the whole request.
            answer = switch own {
            case .audition(let request): audition(request)
            case .question(.whatToSay): "You could say " + sentenceList(youCouldSay(session.song, it: session.itTrackId, pointed: session.pointed, isTrying: session.trying != nil).map { "“\($0)”" })
            case .question(.whatsMissing): whatsMissing(in: session.song).line
            case .export: session.song.tracks.contains { !$0.muted } ? "Making the file" : "There's nothing to export yet"
            }
            applied = session.apply(said: text, intent: Intent(reply: answer, ops: []))
        } else { switch intent.songCommand?.meaning {
        case .history(let step):
            // Taking a change back is the whole request: edits sent along with it would be taken back at once, or
            // be the change that's found. The conversation remembers what was really taken back.
            answer = self.step(step)
            applied = session.apply(said: text, intent: Intent(reply: answer, ops: []))
        case .library(let command):
            applied = session.apply(said: text, intent: intent)
            record = applied.result.record
            let outcome = songs.run(command)
            answer = outcome.answer ?? answer
            songEvent = outcome.event
            // Opening or starting a song replaces this one: a recording asked for in the same breath has no track
            // left. If it couldn't be opened or started, the recording was still meant for it, not for this song.
            if session.generation != generation || (intent.songCommand?.action != .save && outcome.event == nil) { record = nil }
        case nil:
            applied = session.apply(said: text, intent: intent)
            record = applied.result.record
        } }
        return Turn(
            said: text,
            interpretation: interpretation,
            outcome: .applied(applied.result, before: applied.before),
            answer: answer,
            songEvent: songEvent,
            changes: session.generation == generation ? nameChanges(from: songBefore, to: session.song) : [],
            notice: notice,
            record: record,
            exports: interpretation.own == .export && session.song.tracks.contains { !$0.muted }
        )
    }

    /// "a, b or c".
    private func sentenceList(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " or " + items[items.count - 1]
    }

    /// Carries out "try a few …" and the choice that follows, and says what is playing or what was kept.
    private func audition(_ request: AuditionRequest) -> String {
        func trying(_ audition: Audition?) -> String {
            guard let audition else { return "There's nothing else to try there" }
            let names = audition.options.map(\.name).joined(separator: audition.subject == .chords ? "; " : ", ")
            return "Trying \(audition.options.count) \(audition.title): \(names). Say “the second one”, or “none of them”"
        }
        switch request {
        case .start(let subject): return trying(session.tryAFew(subject))
        case .more:
            guard let before = session.trying?.audition.options.map(\.name) else { return "Nothing is being tried" }
            let more = session.tryMore()
            return more?.options.map(\.name) == before ? "Those are all there are. Say “the second one”, or “none of them”" : trying(more)
        case .keep(let place): return session.keep(place).map { "Kept: \($0)" } ?? "There are only \(session.trying?.audition.options.count ?? 0) to choose from"
        case .keepPlaying: return session.keep().map { "Kept: \($0)" } ?? "Nothing is being tried"
        case .keepNone: return session.keepNone() ? "Back to how it was" : "Nothing is being tried"
        }
    }

    /// Carries out "undo", "redo" and "go back to before …", and says what it did in the words that made the change.
    private func step(_ step: HistoryStep) -> String {
        switch step {
        case .undo: session.undo().map { "Took back “\($0)”" } ?? "Nothing to take back"
        case .redo: session.redo().map { "Put back “\($0)”" } ?? "Nothing to put back"
        case .back(let words): session.goBack(before: words).map { "Back to before “\($0)”" } ?? "I can't find “\(words)” in what we've done"
        }
    }

}
