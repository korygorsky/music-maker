// src/input/speech.test.ts, ported, plus the cases the web app left untested (lyrics routing, the interim flush,
// a refused mic), and the real recognizer fed from spoken commands in audio files.
import Foundation
import LumoraCore
import Speech
import Testing
@testable import LumoraInput

/// A stand-in for the recognizer: counts starts and lets the test end sessions and send results.
@MainActor
final class FakeRecognizer: Recognizer {
    var isSupported = true
    var started = 0
    var live: [FakeSession] = []

    func makeSession(onEvent: @escaping @MainActor (RecognitionEvent) -> Void) -> RecognitionSession {
        FakeSession(owner: self, onEvent: onEvent)
    }
}

@MainActor
final class FakeSession: RecognitionSession {
    private weak var owner: FakeRecognizer?
    let send: @MainActor (RecognitionEvent) -> Void

    init(owner: FakeRecognizer, onEvent: @escaping @MainActor (RecognitionEvent) -> Void) {
        self.owner = owner
        send = onEvent
    }

    /// Starts at once, as the web test's fake did.
    func start() {
        owner?.started += 1
        owner?.live.append(self)
        send(.started)
    }

    /// Keeps the session going after `stop()`, as the real recognizer does until it has finished the last words.
    var holdsEnd = false

    /// Ends at once, as the web test's fake did.
    func stop() { if !holdsEnd { end() } }

    func end() {
        owner?.live.removeAll { $0 === self }
        send(.ended)
    }

    /// A session that couldn't start (no mic): an error, then the end, without ever saying it started.
    func failToStart() {
        owner?.live.removeAll { $0 === self }
        send(.error(.failed("no mic")))
        send(.ended)
    }
}

/// A recognizer whose sessions never start (no mic to open).
@MainActor
final class FailingRecognizer: Recognizer {
    var isSupported = true
    var attempts = 0

    func makeSession(onEvent: @escaping @MainActor (RecognitionEvent) -> Void) -> RecognitionSession {
        FailingSession(owner: self, send: onEvent)
    }

    final class FailingSession: RecognitionSession {
        let owner: FailingRecognizer
        let send: @MainActor (RecognitionEvent) -> Void
        init(owner: FailingRecognizer, send: @escaping @MainActor (RecognitionEvent) -> Void) {
            self.owner = owner
            self.send = send
        }
        func start() {
            owner.attempts += 1
            send(.error(.failed("No microphone")))
            send(.ended)
        }
        func stop() {}
    }
}

@MainActor
final class SpeechLog {
    var interims: [String] = []
    var finals: [(String, Route)] = []
    var states: [ListenState] = []

    var callbacks: SpeechCallbacks {
        SpeechCallbacks(onInterim: { self.interims.append($0) }, onFinal: { self.finals.append(($0, $1)) }, onState: { self.states.append($0) })
    }
}

@MainActor
@Suite("Speech input (speech.test.ts)")
struct SpeechInputTests {
    let recognizer = FakeRecognizer()
    let scheduler = ManualScheduler()
    let log = SpeechLog()

    func make() -> SpeechInput { SpeechInput(recognizer: recognizer, callbacks: log.callbacks, scheduler: scheduler) }

    @Test func neverOpensTheMicBeforeTheAppStartsWhateverTheModeKeyDoes() {
        let speech = make()
        speech.setMode(.pushToTalk)
        speech.setMode(.handsFree)
        speech.setRoute(.lyrics(take: 1))
        #expect(recognizer.started == 0)
        speech.enable()
        #expect(recognizer.started == 1)
    }

    @Test func pushToTalkListensOnlyWhileHeldExceptWhileLyricsAreBeingCaught() {
        let speech = make()
        speech.setMode(.pushToTalk)
        speech.enable()
        #expect(recognizer.live.isEmpty)
        speech.holdStart()
        #expect(recognizer.live.count == 1)
        speech.holdEnd()
        #expect(recognizer.live.isEmpty)
        speech.setRoute(.lyrics(take: 1))
        #expect(recognizer.live.count == 1)
        speech.setRoute(.command)
        #expect(recognizer.live.isEmpty)
    }

    @Test func handsFreeRestartsTheRecognizerWhenASessionEnds() {
        let speech = make()
        speech.enable()
        recognizer.live[0].end()
        scheduler.advance(to: 0.2)
        #expect(recognizer.started == 2)
    }

    @Test func hearsNothingWhileMutedAndResumesWhenUnmuted() {
        let speech = make()
        speech.enable()
        speech.setMuted(true)
        #expect(recognizer.live.isEmpty)
        #expect(log.states.last == .muted)
        speech.setRoute(.lyrics(take: 1)) // not even a take's words
        speech.holdStart()
        #expect(recognizer.live.isEmpty)
        speech.setMuted(false)
        #expect(recognizer.live.count == 1)
    }

    // MARK: beyond the web tests

    @Test func sendsFinishedPhrasesWhereTheyBelong() {
        let speech = make()
        speech.enable()
        let session = recognizer.live[0]
        session.send(.result(text: "bring in a", isFinal: false))
        #expect(log.interims.last == "bring in a")
        session.send(.result(text: "Bring in a baseline.", isFinal: true))
        speech.setRoute(.lyrics(take: 1))
        session.send(.result(text: "all along the baseline", isFinal: true))
        #expect(log.finals.map(\.0) == ["Bring in a bassline.", "all along the baseline"]) // lyrics are left as sung
        #expect(log.finals.map(\.1) == [.command, .lyrics(take: 1)])
        #expect(log.interims.last == "")
    }

    @Test func aPhraseGoesWhereItWasGoingWhenItBegan() {
        let speech = make()
        speech.enable()
        let session = recognizer.live[0]
        speech.setRoute(.lyrics(take: 1))
        session.send(.result(text: "bring in a", isFinal: false))
        speech.setRoute(.command) // the take was dropped mid-phrase
        session.send(.result(text: "bring in a base line", isFinal: true))
        session.send(.result(text: "make it", isFinal: false)) // a new phrase
        speech.setRoute(.lyrics(take: 2))
        session.send(.result(text: "make it louder", isFinal: true))
        session.send(.result(text: "shine on", isFinal: true))
        #expect(log.finals.map(\.0) == ["bring in a base line", "make it louder", "shine on"])
        #expect(log.finals.map(\.1) == [.lyrics(take: 1), .command, .lyrics(take: 2)])
    }

    @Test func mutingMidPhraseDoesntTurnSungWordsIntoACommand() {
        let speech = make()
        speech.enable()
        speech.setRoute(.lyrics(take: 1))
        let session = recognizer.live[0]
        session.holdsEnd = true // the real recognizer finishes the phrase before it ends
        session.send(.result(text: "bring in a", isFinal: false))
        speech.setMuted(true)
        speech.setRoute(.command) // a muted take is dropped
        session.send(.result(text: "bring in a bass line", isFinal: true))
        session.end()
        #expect(log.finals.map(\.1) == [.lyrics(take: 1)])
        #expect(log.states.last == .muted)
    }

    @Test func aPhraseLeftUnfinishedDoesntDecideWhereTheNextSessionsWordsGo() {
        let speech = make()
        speech.enable()
        speech.setRoute(.lyrics(take: 1))
        recognizer.live[0].send(.result(text: "shine", isFinal: false))
        recognizer.live[0].end()
        speech.setRoute(.command)
        scheduler.advance(to: 0.2)
        recognizer.live[0].send(.result(text: "louder", isFinal: true))
        #expect(log.finals.map(\.1) == [.command])
    }

    @Test func holdingAgainAtOnceKeepsTheWordsBefore() {
        let speech = make()
        speech.setMode(.pushToTalk)
        speech.enable()
        speech.holdStart()
        recognizer.live[0].send(.result(text: "make it louder", isFinal: false))
        speech.holdEnd()
        speech.holdStart() // before the words were given up on
        #expect(log.finals.map(\.0) == ["make it louder"])
        recognizer.live[0].send(.result(text: "and", isFinal: false))
        scheduler.advance(to: 2)
        #expect(log.finals.count == 1)
    }

    @Test func pushToTalkUsesTheLastWordsIfNoFinalComes() {
        let speech = make()
        speech.setMode(.pushToTalk)
        speech.enable()
        speech.holdStart()
        recognizer.live[0].send(.result(text: "make it louder", isFinal: false))
        speech.holdEnd()
        scheduler.advance(to: 1.1)
        #expect(log.finals.isEmpty)
        scheduler.advance(to: 1.3)
        #expect(log.finals.map(\.0) == ["make it louder"])
        #expect(log.interims.last == "")
    }

    @Test func aFinalArrivingAfterLettingGoCancelsTheFlush() {
        let speech = make()
        speech.setMode(.pushToTalk)
        speech.enable()
        speech.holdStart()
        let session = recognizer.live[0]
        session.send(.result(text: "make it", isFinal: false))
        speech.holdEnd()
        session.send(.result(text: "Make it louder.", isFinal: true))
        scheduler.advance(to: 2)
        #expect(log.finals.map(\.0) == ["Make it louder."])
    }

    @Test func aRefusedMicBlocksUntilTheAppStartsAgain() {
        let speech = make()
        speech.enable()
        recognizer.live[0].send(.error(.notAllowed))
        recognizer.live[0].end()
        scheduler.advance(to: 1)
        #expect(recognizer.started == 1)
        #expect(log.states.last == .blocked)
        speech.setMode(.pushToTalk)
        #expect(log.states.last == .blocked)
    }

    @Test func saysWhenThisMacCantRecognizeSpeech() {
        recognizer.isSupported = false
        let speech = make()
        speech.enable()
        #expect(recognizer.started == 0)
        #expect(log.states.last == .unsupported)
    }

    @Test func backsOffWhileSessionsCantStartAndRecoversWhenOneDoes() {
        let failing = FailingRecognizer()
        let speech = SpeechInput(recognizer: failing, callbacks: log.callbacks, scheduler: scheduler)
        speech.enable()
        #expect(failing.attempts == 1)
        // 0.3, 0.6, 1.2, 2.4, 4.8, then every 5 s: not every 150 ms.
        scheduler.advance(to: 10)
        #expect(failing.attempts == 6)
        scheduler.advance(to: 60)
        #expect(failing.attempts == 16)
    }

    @Test func aSessionThatStartsResetsTheBackoff() {
        let speech = make()
        speech.enable()
        recognizer.live[0].end()
        scheduler.advance(to: 0.15)
        #expect(recognizer.started == 2)
        recognizer.live[0].end()
        scheduler.advance(to: 0.3)
        #expect(recognizer.started == 3) // each ended after starting: the normal 150 ms
    }

    @Test func ignoresEventsFromASessionThatsBeenReplaced() {
        let speech = make()
        speech.enable()
        let old = recognizer.live[0]
        old.end()
        scheduler.advance(to: 0.2)
        old.send(.result(text: "stale", isFinal: true))
        #expect(log.finals.isEmpty)
    }

    @Test func reportsTheIdleStateOnceASessionHasEnded() {
        let speech = make()
        speech.setMode(.pushToTalk)
        speech.enable()
        #expect(log.states.last == .idle)
        speech.holdStart()
        #expect(log.states.last == .listening)
        speech.holdEnd()
        #expect(log.states.last == .idle)
    }
}

@Suite("Music vocabulary")
struct MusicVocabularyTests {
    @Test(arguments: [
        ("Bring in a baseline.", "Bring in a bassline."),
        ("bring in a base line", "bring in a bassline"),
        ("Baseline louder", "Bassline louder"),
        ("make the base louder", "make the bass louder"),
        ("add a slap base", "add a slap bass"),
        ("base guitar please", "bass guitar please"),
        ("Base drum on every beat", "Bass drum on every beat"),
        ("two baselines", "two basslines"),
        ("Bring in a vaseline.", "Bring in a bassline."),
        ("Vaseline up", "Bassline up"),
        ("based on the chords", "based on the chords"),
        ("the bass is fine", "the bass is fine"),
        ("  D minor 7 ", "D minor 7"),
    ])
    func fixesWhatTheRecognizerMishears(_ c: (String, String)) {
        #expect(MusicVocabulary.commandText(c.0) == c.1)
    }

    @Test func expectsBassline() {
        #expect(MusicVocabulary.phrases.contains("bassline"))
    }
}

/// The real recognizer (SpeechAnalyzer), fed spoken commands from audio files. Needs the on-device English model,
/// which the system keeps once any app has used it.
@MainActor
@Suite("Speech recognition on this Mac", .serialized, .timeLimit(.minutes(2)))
struct AnalyzerRecognizerTests {
    nonisolated static let available: Bool = SpeechTranscriber.isAvailable

    /// Runs one file through a session and returns the finished phrases.
    func transcribe(_ file: String) async throws -> [String] {
        let audio = try FileSpeechAudio(url: audioFixture(file))
        var finals: [String] = []
        var errors: [RecognitionError] = []
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let session = AnalyzerRecognizer(locale: Locale(identifier: "en-US")) { audio }.makeSession { event in
                switch event {
                case let .result(text, true): finals.append(text)
                case let .error(error): errors.append(error)
                case .ended: done.resume()
                default: break
                }
            }
            session.start()
            // The file and its trailing silence are fed at once; give the recognizer time, then finalize.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))
                session.stop()
            }
        }
        #expect(errors.isEmpty, "\(errors)")
        return finals
    }

    @Test(.enabled(if: available), arguments: [
        ("speech-bassline.m4a", ["bring in", "bass"]),
        ("speech-organ.m4a", ["organ", "leslie", "phaser"]),
        ("speech-chords.m4a", ["disco", "d minor 7", "f major 7"]),
    ])
    func hearsASpokenCommand(_ c: (String, [String])) async throws {
        let heard = try await transcribe(c.0).joined(separator: " ")
        let command = MusicVocabulary.commandText(heard).lowercased()
        for word in c.1 { #expect(command.contains(word), "\(c.0): heard \"\(heard)\"") }
    }

    @Test(.enabled(if: available))
    func pushToTalkCarriesAPhraseThroughToACommand() async throws {
        let log = SpeechLog()
        let audio = try FileSpeechAudio(url: audioFixture("speech-bassline.m4a"))
        let speech = SpeechInput(recognizer: AnalyzerRecognizer(locale: Locale(identifier: "en-US")) { audio }, callbacks: log.callbacks)
        speech.setMode(.pushToTalk)
        speech.enable()
        speech.holdStart()
        try await Task.sleep(for: .seconds(4))
        speech.holdEnd() // finalizes what was heard
        for _ in 0..<60 where log.finals.isEmpty || log.states.last != .idle { try await Task.sleep(for: .milliseconds(100)) }
        let said = log.finals.map(\.0).joined(separator: " ").lowercased()
        #expect(said.contains("bassline") || said.contains("bass line"), "heard \"\(said)\"")
        #expect(log.finals.allSatisfy { $0.1 == .command })
        #expect(log.states.contains(.listening))
        #expect(log.states.last == .idle)
    }
}
