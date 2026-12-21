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
    var refuseNextStart = false

    func makeSession() -> RecognitionSession { FakeSession(owner: self) }
}

@MainActor
final class FakeSession: RecognitionSession {
    var onStart: (() -> Void)?
    var onResult: ((String, Bool) -> Void)?
    var onError: ((RecognitionError) -> Void)?
    var onEnd: (() -> Void)?
    private weak var owner: FakeRecognizer?

    init(owner: FakeRecognizer) { self.owner = owner }

    func start() throws {
        guard let owner else { return }
        if owner.refuseNextStart {
            owner.refuseNextStart = false
            throw RecognitionError.failed("busy")
        }
        owner.started += 1
        owner.live.append(self)
        onStart?()
    }

    /// Ends at once, as the web test's fake did.
    func stop() { end() }

    func end() {
        owner?.live.removeAll { $0 === self }
        onEnd?()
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
        speech.setRoute(.lyrics)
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
        speech.setRoute(.lyrics)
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
        speech.setRoute(.lyrics) // not even a take's words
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
        session.onResult?("bring in a", false)
        #expect(log.interims.last == "bring in a")
        session.onResult?("Bring in a baseline.", true)
        speech.setRoute(.lyrics)
        session.onResult?("all along the baseline", true)
        #expect(log.finals.map(\.0) == ["Bring in a bassline.", "all along the baseline"]) // lyrics are left as sung
        #expect(log.finals.map(\.1) == [.command, .lyrics])
        #expect(log.interims.last == "")
    }

    @Test func pushToTalkUsesTheLastWordsIfNoFinalComes() {
        let speech = make()
        speech.setMode(.pushToTalk)
        speech.enable()
        speech.holdStart()
        recognizer.live[0].onResult?("make it louder", false)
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
        session.onResult?("make it", false)
        speech.holdEnd()
        session.onResult?("Make it louder.", true)
        scheduler.advance(to: 2)
        #expect(log.finals.map(\.0) == ["Make it louder."])
    }

    @Test func aRefusedMicBlocksUntilTheAppStartsAgain() {
        let speech = make()
        speech.enable()
        recognizer.live[0].onError?(.notAllowed)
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

    @Test func triesAgainWhenASessionWontStart() {
        recognizer.refuseNextStart = true
        let speech = make()
        speech.enable()
        #expect(recognizer.started == 0)
        scheduler.advance(to: 0.35)
        #expect(recognizer.started == 1)
        #expect(log.states.last == .listening)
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
        let session = AnalyzerRecognizer(locale: Locale(identifier: "en-US")) { audio }.makeSession()
        var finals: [String] = []
        var errors: [RecognitionError] = []
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            session.onResult = { text, isFinal in if isFinal { finals.append(text) } }
            session.onError = { errors.append($0) }
            session.onEnd = { done.resume() }
            do { try session.start() } catch { done.resume(throwing: error) }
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
