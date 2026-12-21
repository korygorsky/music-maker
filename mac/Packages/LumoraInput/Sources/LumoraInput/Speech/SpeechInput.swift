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
public enum Route: String, Sendable {
    case command, lyrics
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

/// One stretch of listening, from start until it's stopped or fails. The browser's SpeechRecognition object.
@MainActor
public protocol RecognitionSession: AnyObject {
    var onStart: (() -> Void)? { get set }
    /// Unfinished words as they change (`isFinal` false), then each finished phrase.
    var onResult: ((_ text: String, _ isFinal: Bool) -> Void)? { get set }
    var onError: ((RecognitionError) -> Void)? { get set }
    /// Always called once the session is over, after any error and any last results.
    var onEnd: (() -> Void)? { get set }
    /// Throws if a session can't start right now (the last one hasn't let go yet).
    func start() throws
    /// Stops listening; what was heard is still finalized and reported before `onEnd`.
    func stop()
}

@MainActor
public protocol Recognizer: AnyObject {
    /// False when this Mac can't recognize speech at all.
    var isSupported: Bool { get }
    func makeSession() -> RecognitionSession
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
    private var pendingInterim = ""
    private var interimTimer: ScheduledWork?
    private var retry: ScheduledWork?

    /// How long after a session ends to start the next, and how long to wait when one won't start.
    static let restartDelay: Duration = .milliseconds(150)
    static let retryDelay: Duration = .milliseconds(300)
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

    /// Lyrics capture needs the recognizer on even in push-to-talk mode.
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
        interimTimer?.cancel()
        if !wanted { interimTimer = scheduler.schedule(after: Self.interimFlushDelay) { [weak self] in self?.flushInterim() } }
    }

    /// Should the recognizer be running right now? The one place that decides.
    private var wanted: Bool {
        guard !unsupported, enabled, !blocked, !muted else { return false }
        return mode == .handsFree || route == .lyrics || holding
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
        let session = recognizer.makeSession()
        session.onStart = { [weak self] in
            guard let self else { return }
            running = true
            cb.onState(.listening)
        }
        session.onResult = { [weak self] text, isFinal in self?.heard(text, isFinal: isFinal) }
        session.onError = { [weak self] error in
            guard let self else { return }
            switch error {
            case .notAllowed:
                blocked = true
                cb.onState(.blocked)
            case .unavailable:
                unsupported = true
                cb.onState(.unsupported)
            case .failed:
                break // the session ends; onEnd restarts it if still wanted
            }
        }
        session.onEnd = { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            running = false
            self.session = nil
            if wanted { schedule(after: Self.restartDelay) }
            else if !blocked, !unsupported { cb.onState(idleState) }
        }
        self.session = session
        do {
            try session.start()
        } catch {
            // The last session hasn't fully let go; try again shortly.
            self.session = nil
            schedule(after: Self.retryDelay)
        }
    }

    private func schedule(after delay: Duration) {
        retry?.cancel()
        retry = scheduler.schedule(after: delay) { [weak self] in
            guard let self, wanted else { return }
            begin()
        }
    }

    private func heard(_ raw: String, isFinal: Bool) {
        let text = route == .command ? MusicVocabulary.commandText(raw) : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            pendingInterim = ""
            interimTimer?.cancel()
            if !text.isEmpty { cb.onFinal(text, route) }
        } else {
            pendingInterim = text
        }
        cb.onInterim(pendingInterim)
    }

    private func flushInterim() {
        guard !pendingInterim.isEmpty else { return }
        let text = pendingInterim
        pendingInterim = ""
        cb.onInterim("")
        cb.onFinal(text, route)
    }
}
