// Speech to text (src/input/speech.ts). Hands-free keeps listening and restarts itself; push-to-talk listens only
// while a key is held. The state machine is the web app's, unchanged; what it drives is now a `Recognizer`
// (SpeechAnalyzer on this Mac, see AnalyzerRecognizer.swift) in place of the browser's SpeechRecognition.
import Foundation
import LumoraCore

public enum ListenMode: String, Sendable {
    case handsFree = "hands-free"
    case pushToTalk = "push-to-talk"
}

public enum ListenState: String, Sendable {
    case off, muted, listening, idle, blocked, unsupported
}

/// Where finished sentences go: commands for the producer, or the words of a melody being sung.
public enum Route: Equatable, Sendable {
    case command
    /// The words of this take (the app numbers them).
    case lyrics(take: Int)
}

/// Why a recognition session failed.
public enum RecognitionError: Error, Equatable, Sendable {
    /// The person said no to the microphone: nothing will work until they allow it.
    case notAllowed
    /// Speech recognition can't run here (no on-device model for the language, say).
    case unavailable(String)
    /// This session failed; the next one may not.
    case failed(String)
}

/// What a recognition session reports, in the order it happens. `ended` always comes last, after any error and
/// any last results.
public enum RecognitionEvent: Equatable, Sendable {
    case started
    /// Unfinished words as they change (`isFinal` false), then each finished phrase.
    case result(text: String, isFinal: Bool)
    case error(RecognitionError)
    case ended
}

/// One stretch of listening, from start until it's stopped or fails. The browser's SpeechRecognition object.
@MainActor
public protocol RecognitionSession: AnyObject {
    func start()
    /// Stops listening; what was heard is still finalized and reported before `ended`.
    func stop()
}

@MainActor
public protocol Recognizer: AnyObject {
    /// False when this Mac can't recognize speech at all.
    var isSupported: Bool { get }
    /// A new session, which reports everything to `onEvent` on the main actor.
    func makeSession(onEvent: @escaping @MainActor (RecognitionEvent) -> Void) -> RecognitionSession
}

public struct SpeechCallbacks {
    public var onInterim: (String) -> Void
    public var onFinal: (String, Route) -> Void
    public var onState: (ListenState) -> Void

    public init(onInterim: @escaping (String) -> Void, onFinal: @escaping (String, Route) -> Void, onState: @escaping (ListenState) -> Void) {
        self.onInterim = onInterim
        self.onFinal = onFinal
        self.onState = onState
    }
}

@MainActor
public final class SpeechInput {
    public private(set) var mode: ListenMode = .handsFree
    /// Where the next phrase goes. One already begun goes where it was going when it began.
    public private(set) var route: Route = .command
    private let recognizer: Recognizer
    private let cb: SpeechCallbacks
    private let scheduler: Scheduler
    private var session: RecognitionSession?
    private var enabled = false // the app has started; nothing listens before that
    private var blocked = false // the person denied the microphone
    private var unsupported: Bool
    private var holding = false
    private var muted = false // the person muted the mic: nothing is heard, commands or lyrics
    private var running = false
    /// The phrase being heard: its words so far, and where it goes.
    private var phrase: (text: String, route: Route)?
    private var interimTimer: ScheduledWork?
    private var restart: ScheduledWork?
    /// Counts sessions, so a late event from one that's been replaced is ignored.
    private var sessionNumber = 0
    /// Sessions in a row that ended without ever starting (no mic, say): each waits twice as long to try again.
    private var failedStarts = 0

    /// How long after a session ends to start the next. One that never started backs off from here to `maxBackoff`.
    static let restartDelay: Duration = .milliseconds(150)
    static let maxBackoff: Duration = .seconds(5)
    /// After push-to-talk lets go: if no final arrives in this long, the last unfinished words are used.
    static let interimFlushDelay: Duration = .milliseconds(1200)

    public init(recognizer: Recognizer, callbacks: SpeechCallbacks, scheduler: Scheduler = MainActorScheduler()) {
        self.recognizer = recognizer
        cb = callbacks
        self.scheduler = scheduler
        unsupported = !recognizer.isSupported
    }

    /// Called once the app has started (and the person has interacted, so the mic prompt is expected).
    public func enable() {
        enabled = true
        reconcile()
    }

    public func setMode(_ mode: ListenMode) {
        self.mode = mode
        reconcile()
    }

    /// Where phrases go from the next one on: one that began as sung words can't turn into a command by being
    /// finished late, and a command can't turn into words. Lyrics capture needs the recognizer on even in
    /// push-to-talk mode.
    public func setRoute(_ route: Route) {
        self.route = route
        reconcile()
    }

    /// Mute: stop hearing anything until unmuted (noise around, a conversation that isn't for the app).
    public func setMuted(_ muted: Bool) {
        self.muted = muted
        reconcile()
    }

    public func holdStart() {
        guard mode == .pushToTalk, !holding else { return }
        holding = true
        reconcile()
    }

    public func holdEnd() {
        guard holding else { return }
        holding = false
        reconcile()
        // If the recognizer never finalizes what it heard, use the last unfinished words.
        stopWaitingForFinal()
        if !wanted { interimTimer = scheduler.schedule(after: Self.interimFlushDelay) { [weak self] in self?.flushInterim() } }
    }

    /// Should the recognizer be running right now? The one place that decides.
    private var wanted: Bool {
        guard !unsupported, enabled, !blocked, !muted else { return false }
        return mode == .handsFree || route != .command || holding
    }

    /// Starts or stops recognition to match `wanted`, and reports the state when nothing is running.
    private func reconcile() {
        if unsupported { return cb.onState(.unsupported) }
        if blocked { return cb.onState(.blocked) }
        if wanted { return begin() }
        session?.stop()
        if !running { cb.onState(idleState) }
    }

    private var idleState: ListenState {
        if muted { return .muted }
        return enabled && mode == .pushToTalk ? .idle : .off
    }

    private func begin() {
        guard !unsupported, !running, session == nil else { return }
        // Words the last session never finished: push-to-talk still wants them; otherwise they're gone.
        if interimTimer != nil { flushInterim() }
        phrase = nil
        sessionNumber += 1
        let number = sessionNumber
        let session = recognizer.makeSession { [weak self] event in
            guard let self, number == sessionNumber else { return }
            handle(event)
        }
        self.session = session
        session.start()
    }

    private func handle(_ event: RecognitionEvent) {
        switch event {
        case .started:
            running = true
            failedStarts = 0
            cb.onState(.listening)
        case let .result(text, isFinal):
            heard(text, isFinal: isFinal)
        case .error(.notAllowed):
            blocked = true
            cb.onState(.blocked)
        case .error(.unavailable):
            unsupported = true
            cb.onState(.unsupported)
        case .error(.failed):
            break // the session ends; .ended restarts it if still wanted
        case .ended:
            if !running { failedStarts += 1 }
            running = false
            session = nil
            if wanted { scheduleRestart() }
            else if !blocked, !unsupported { cb.onState(idleState) }
        }
    }

    private func scheduleRestart() {
        let backoff = Self.restartDelay * (1 << min(failedStarts, 6))
        restart?.cancel()
        restart = scheduler.schedule(after: failedStarts == 0 ? Self.restartDelay : min(backoff, Self.maxBackoff)) { [weak self] in
            guard let self, wanted else { return }
            begin()
        }
    }

    private func heard(_ raw: String, isFinal: Bool) {
        let route = phrase?.route ?? route
        let text = route == .command ? MusicVocabulary.commandText(raw) : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            phrase = nil
            stopWaitingForFinal()
            if !text.isEmpty { cb.onFinal(text, route) }
        } else if phrase != nil || !text.isEmpty {
            phrase = (text, route)
        }
        cb.onInterim(phrase?.text ?? "")
    }

    private func flushInterim() {
        stopWaitingForFinal()
        guard let (text, route) = phrase else { return }
        phrase = nil
        cb.onInterim("")
        if !text.isEmpty { cb.onFinal(text, route) }
    }

    private func stopWaitingForFinal() {
        interimTimer?.cancel()
        interimTimer = nil
    }
}
