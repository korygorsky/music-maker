// The app without its window: what src/main.ts does. Sentences go to Claude (or the offline rules) and come back
// as edits; every edit reaches the sound, the tunnel and the panels; songs are kept as you go. The views draw
// what's here and call it back.
import Foundation
import LumoraAudio
import LumoraCore
import LumoraInput
import LumoraIntent
import Observation
import OSLog

@MainActor
@Observable
public final class Studio {
    /// What the studio is built on. The app passes the real ones; tests pass fakes.
    @MainActor
    public struct Parts {
        public var store: KeyValueStore
        public var engine: AudioEngine
        public var microphone: MicDriver
        /// Speech recognition, listening to the studio's microphone.
        public var recognizer: @MainActor (Microphone) -> Recognizer
        public var claude: any IntentTransport
        public var scheduler: LumoraCore.Scheduler
        /// Seconds, on a clock that only goes forward.
        public var clock: () -> Double

        public init(store: KeyValueStore, engine: AudioEngine, microphone: MicDriver,
                    recognizer: @escaping @MainActor (Microphone) -> Recognizer, claude: any IntentTransport,
                    scheduler: LumoraCore.Scheduler = MainActorScheduler(), clock: @escaping () -> Double = { hostSeconds() }) {
            self.store = store
            self.engine = engine
            self.microphone = microphone
            self.recognizer = recognizer
            self.claude = claude
            self.scheduler = scheduler
            self.clock = clock
        }
    }

    // MARK: On screen

    public let stream: StreamLog
    public let status = StatusLine()
    public let hud = NoteHud()
    public let chips = TrackChips()
    public let tapButton: TapButton
    public let micMeter: MicMeter
    @ObservationIgnored public private(set) lazy var songs = SongsPanel(
        library: library, document: document,
        actions: .init(save: { [unowned self] in save(as: $0) }, open: { [unowned self] in openSong($0) }, startNew: { [unowned self] in startNewSong() })
    )

    /// Start was pressed: the sound and the mic are up. Before that nothing plays or listens.
    public private(set) var isStarted = false
    public private(set) var isPlaying = true
    public private(set) var isMicMuted = false
    /// H: only the tunnel (and the note display while singing).
    public private(set) var hidesOverlays = false
    /// The start screen's line about the song it picked up again.
    public private(set) var resumeText: String?
    /// What the start screen's connection test found.
    public private(set) var claudeCheck = ""

    // MARK: Underneath

    public let playback: Playback
    public let session = Session()
    @ObservationIgnored private let document: SongDocument
    @ObservationIgnored private let library: SongLibrary
    @ObservationIgnored private let interpreter: IntentInterpreter
    @ObservationIgnored private let producer: Producer
    @ObservationIgnored private let mic: Microphone
    @ObservationIgnored private let takes: TakeFlow
    @ObservationIgnored private let scheduler: LumoraCore.Scheduler
    @ObservationIgnored private let stopwatch: Stopwatch
    @ObservationIgnored private var listenState = ListenState.off
    @ObservationIgnored private var micChanges: MicSubscription?
    @ObservationIgnored private var heardNotes: NoteSubscription?
    /// The sentence being handled, which the next one waits for.
    @ObservationIgnored private var queue: Task<Void, Never>?

    @ObservationIgnored private lazy var speech = SpeechInput(
        recognizer: makeRecognizer(mic),
        callbacks: SpeechCallbacks(
            onInterim: { [weak self] in self?.status.hear($0) },
            onFinal: { [weak self] text, route in
                if route == .lyrics { self?.takes.hear(text) } else { self?.say(text) }
            },
            onState: { [weak self] state in
                self?.listenState = state
                self?.showListenState()
            }
        ),
        scheduler: scheduler
    )
    @ObservationIgnored private let makeRecognizer: @MainActor (Microphone) -> Recognizer

    public init(_ parts: Parts) {
        scheduler = parts.scheduler
        makeRecognizer = parts.recognizer
        stopwatch = Stopwatch(now: parts.clock)
        playback = Playback(engine: parts.engine, scheduler: parts.scheduler)
        let stream = StreamLog(scheduler: parts.scheduler)
        let tapButton = TapButton(scheduler: parts.scheduler)
        let status = status
        self.stream = stream
        self.tapButton = tapButton

        let mic = Microphone(store: parts.store, driver: parts.microphone)
        self.mic = mic
        micMeter = MicMeter(microphone: mic) { message in
            status.answer(message)
            stream.notice(message)
        }
        let recorder = MelodyRecorder(clock: parts.engine, microphone: mic, scheduler: parts.scheduler)
        let takes = TakeFlow(recorder: recorder, session: session, hud: hud, status: status, stream: stream,
                             scheduler: parts.scheduler, stopwatch: stopwatch)
        self.takes = takes

        library = SongLibrary(store: parts.store)
        document = SongDocument(library: library, session: session, events: .init(
            onSwitch: { _ in
                takes.cancel()
                tapButton.reset()
            },
            onStorageProblem: { stream.notice($0) }
        ), scheduler: parts.scheduler)
        interpreter = IntentInterpreter(transport: parts.claude)
        producer = Producer(interpreter: interpreter, session: session, document: document, library: library)

        connect()
        // Pick up where the last run left off: the song that was open is kept, so this only opens it again.
        if let resumed = document.resume() {
            resumeText = "Picks up where you left off: \(resumed.name) · \(describeSaved(resumed, now: Date()))."
        }
        showListenState()
    }

    private func connect() {
        session.subscribe { [weak self] _ in self?.sync() }
        takes.routeSpeech = { [weak self] in self?.speech.setRoute($0) }
        takes.onEnd = { [weak self] in self?.showListenState() }
        tapButton.onTempo = { [session] in session.setTempo($0) }
        tapButton.onRunEnd = { [weak self] run in
            guard let self else { return }
            stream.push(StreamField("t", stopwatch.stamp), StreamField("event", "tempo.tap"),
                        StreamField("bpm", .number(session.song.bpm)), StreamField("taps", .number(run.taps)))
            status.answer("\(numberText(session.song.bpm)) BPM")
        }
        heardNotes = playback.engine.onNote { [chips] in chips.flash($0.trackID) }
        // Mute lives in one place, the mic; voice commands and the button follow it.
        micChanges = mic.subscribe { [weak self] status in
            guard let self, status.muted != isMicMuted else { return }
            isMicMuted = status.muted
            speech.setMuted(status.muted)
        }
    }

    // MARK: Starting

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        stopwatch.restart()
        startSound()
        speech.enable()
        // Open the mic now, not at the first recording, so the meter shows whether it hears you before you sing.
        Task { try? await mic.open() } // the meter says when it can't, and why
        sync()
        showListenState()
        stream.push(StreamField("t", stopwatch.stamp), StreamField("event", "session.start"),
                    StreamField("hint", "talk to start: 'we want some disco chords'"))
        tick()
    }

    private func startSound() {
        do { try playback.start() } catch {
            Logger.studio.error("The sound didn't start: \(String(describing: error), privacy: .public)")
            status.answer("No sound: couldn't open the output")
            stream.notice("Couldn't start the sound (\(error.localizedDescription)). Press P to try again.")
        }
    }

    /// Keeps the stream's clock moving.
    private func tick() {
        stream.showSession(session.song, elapsed: stopwatch.elapsed)
        _ = scheduler.schedule(after: .seconds(1)) { [weak self] in self?.tick() }
    }

    /// Everything that shows or plays the session catches up with it. Before Start nothing is shown or playing
    /// yet (a resumed song loads then); start() syncs once the sound is up.
    private func sync() {
        guard isStarted else { return }
        let song = session.song
        playback.update(song, takes: session.takes)
        tapButton.showTempo(song.bpm)
        isPlaying = song.playing
        chips.show(song)
        stream.showSession(song, elapsed: stopwatch.elapsed)
    }

    private func showListenState() {
        if !takes.isRecording { status.show(listenState, started: isStarted) }
    }

    // MARK: Sentences

    /// Takes a sentence, typed or said. Each is read against the song as the previous one left it.
    public func say(_ text: String) {
        start()
        status.hear("")
        let previous = queue
        queue = Task {
            await previous?.value
            await handle(text)
        }
    }

    /// A typed sentence; blank ones do nothing.
    public func submit(_ typed: String) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { say(text) }
    }

    private func handle(_ text: String) async {
        let entry = stream.push(StreamField("t", stopwatch.stamp), StreamField("event", "voice.prompt"),
                                StreamField("transcript", .string(text)), StreamField("intent", .raw("…")))
        status.set("THINKING", .thinking)
        let turn = await producer.say(text)
        if let problem = turn.interpretation.problem { Logger.studio.warning("Claude: \(problem, privacy: .public)") }

        guard case .applied(let applied, let before) = turn.outcome else {
            stream.fill(entry, StreamField("intent", .object([StreamField("action", "none")])),
                        StreamField("skipped", "another song was opened meanwhile"))
            return showListenState()
        }
        for warning in applied.warnings { Logger.studio.warning("\(warning, privacy: .public)") }
        let edits = turn.interpretation.intent.ops.map { StreamValue.json(describeOp($0, before: before, after: applied.song)) }
        let intent: StreamValue = switch edits.count {
        case 0: .object([StreamField("action", "none")])
        case 1: edits[0]
        default: .list(edits)
        }
        stream.fill(entry, StreamField("intent", intent), StreamField("via", .string(turn.interpretation.via)))
        if let notice = turn.notice { stream.notice(notice) }
        if let event = turn.songEvent { log(event) }
        status.answer(turn.answer)
        if let request = turn.record { record(request) } else { showListenState() }
    }

    private func record(_ request: RecordRequest) {
        guard playback.isRunning else {
            status.answer("No sound, so there's no beat to sing to")
            return showListenState()
        }
        Task { await takes.record(request) }
    }

    /// R: record a lead line, as if it had been asked for out loud.
    public func sing() {
        if isStarted, !takes.isRecording { say("I want to put in a lead line, I'll sing it to you") }
    }

    /// Escape: drops the take being sung. False if there was none.
    @discardableResult
    public func cancelTake() -> Bool {
        defer { takes.cancel() }
        return takes.isRecording
    }

    // MARK: Songs

    private func save(as name: String) -> NameResult {
        let result = document.save(name)
        if case .ok(let name) = result { log(.saved(name: name)) }
        return result
    }

    private func openSong(_ id: String) -> NameResult {
        let result = document.open(id)
        switch result {
        case .ok(let name):
            resumeText = nil
            log(.opened(name: name))
            status.answer("“\(name)”")
        case .failed(let error): status.answer(error)
        }
        return result
    }

    public func startNewSong() {
        document.startNew()
        resumeText = nil
        log(.started(name: document.name))
        status.answer("New song")
    }

    private func log(_ event: SongEvent) {
        guard isStarted else { return }
        let (action, name) = switch event {
        case .saved(let name): ("session.save", name)
        case .opened(let name): ("session.open", name)
        case .started(let name): ("session.new", name)
        }
        stream.push(StreamField("t", stopwatch.stamp), StreamField("event", .string(action)), StreamField("name", .string(name)))
    }

    /// Saves now, if anything changed: before quitting, and whenever the app goes to the background.
    public func saveNow() { document.flush() }

    // MARK: Controls

    public func togglePlaying() {
        guard isStarted else { return }
        if !playback.isRunning { startSound() }
        session.togglePlaying()
    }

    /// A chip was clicked: that track goes quiet, or comes back.
    public func toggleTrack(_ id: String) {
        guard let muted = session.toggleTrack(id) else { return }
        stream.push(StreamField("t", stopwatch.stamp), StreamField("event", muted ? "track.mute" : "track.unmute"), StreamField("track", .string(id)))
        status.answer(muted ? "\(id) muted" : "\(id) back in")
    }

    /// Mutes or unmutes the mic, voice commands included (noise around, a conversation not for the app). A take
    /// being sung stops.
    public func toggleMicMute() {
        mic.setMuted(!mic.isMuted)
        status.answer(mic.isMuted ? "Mic muted · Shift+M to unmute" : "Mic on")
    }

    /// Before Start this only picks the mode; the mic opens when the session starts.
    public func toggleListenMode() {
        speech.setMode(speech.mode == .handsFree ? .pushToTalk : .handsFree)
        status.answer(speech.mode == .handsFree ? "Hands-free: just talk" : "Push-to-talk: hold Space")
    }

    public func holdToTalk(_ holding: Bool) {
        if holding { speech.holdStart() } else { speech.holdEnd() }
    }

    /// A tap on the beat, at an event's timestamp (seconds).
    public func tapTempo(at time: Double) {
        if isStarted { tapButton.tap(at: time) }
    }

    public func toggleOverlays() { hidesOverlays.toggle() }

    /// One small question, to tell whether Claude can be reached before starting.
    public func checkClaude() async {
        claudeCheck = "Checking…"
        let clock = ContinuousClock()
        let asked = clock.now
        claudeCheck = switch await interpreter.check() {
        case .success(let answer): "Claude is ready (\(answer.model), \(fixed((clock.now - asked) / .seconds(1), 1))s)"
        case .failure(let failure): "Not connected: \(failure.message). The app will use offline rules."
        }
    }
}
