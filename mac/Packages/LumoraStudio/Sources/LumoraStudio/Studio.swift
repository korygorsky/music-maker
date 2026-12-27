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
        /// Where exported songs go. Nil: nowhere, and asking for one says so.
        public var exports: URL?
        public var scheduler: LumoraCore.Scheduler
        /// Seconds, on a clock that only goes forward.
        public var clock: () -> Double

        public init(store: KeyValueStore, engine: AudioEngine, microphone: MicDriver,
                    recognizer: @escaping @MainActor (Microphone) -> Recognizer, claude: any IntentTransport, exports: URL? = nil,
                    scheduler: LumoraCore.Scheduler = MainActorScheduler(), clock: @escaping () -> Double = { hostSeconds() }) {
            self.store = store
            self.engine = engine
            self.microphone = microphone
            self.recognizer = recognizer
            self.claude = claude
            self.exports = exports
            self.scheduler = scheduler
            self.clock = clock
        }
    }

    // MARK: On screen

    public let stream: StreamLog
    public let status = StatusLine()
    public let hud = NoteHud()
    public let chips = TrackChips()
    /// The last song exported, if one was.
    public private(set) var lastExport: URL?
    /// Called with each exported file, so the app can show it in the Finder.
    @ObservationIgnored public var onExport: ((URL) -> Void)?
    @ObservationIgnored private let exportsFolder: URL?
    @ObservationIgnored private var exporting: Task<Void, Never>?
    /// What is pointed at, as it's called: "bass", "verse". Nil when nothing is.
    public private(set) var pointedName: String?
    /// A few things that could be said now, likeliest first. Empty before Start.
    public private(set) var hints: [String] = []
    /// The versions being tried, when a few are.
    public let trying = TryPanel()
    public let strip: SongStrip
    public let tapButton: TapButton
    /// Lines the picture up with the sound; while it's on, taps go to it.
    public let lineUp: LineUp
    public let micMeter: MicMeter
    @ObservationIgnored public private(set) lazy var songs = SongsPanel(
        library: library, document: document,
        actions: .init(save: { [unowned self] in save(as: $0) }, open: { [unowned self] in open($0) }, startNew: { [unowned self] in startNewSong() })
    )

    /// Start was pressed: the sound and the mic are up. Before that nothing plays or listens.
    public private(set) var isStarted = false
    public private(set) var isPlaying = true
    public private(set) var isMicMuted = false
    /// H: only the tunnel (and the note display while singing).
    public private(set) var hidesOverlays = false
    /// The start screen's line about the song it picked up again.
    public private(set) var resumeText: String?
    /// The start screen's line about songs that can't be read.
    public private(set) var songsProblem: String?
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
                switch route {
                case .command: self?.say(text)
                case .lyrics(let take): self?.takes.hear(text, take: take)
                }
            },
            onState: { [weak self] state in
                self?.listenState = state
                self?.showListenState()
            }
        ),
        scheduler: scheduler
    )
    @ObservationIgnored private let makeRecognizer: @MainActor (Microphone) -> Recognizer
    @ObservationIgnored private var nextTry: ScheduledWork?
    @ObservationIgnored private var pacedTurn: Int?

    public init(_ parts: Parts) {
        scheduler = parts.scheduler
        exportsFolder = parts.exports
        makeRecognizer = parts.recognizer
        playback = Playback(engine: parts.engine)
        strip = SongStrip(engine: parts.engine)
        let stream = StreamLog(scheduler: parts.scheduler, clock: parts.clock)
        let tapButton = TapButton(scheduler: parts.scheduler)
        let status = status
        self.stream = stream
        self.tapButton = tapButton
        lineUp = LineUp(engine: parts.engine, store: parts.store)

        let mic = Microphone(store: parts.store, driver: parts.microphone)
        self.mic = mic
        micMeter = MicMeter(microphone: mic) { message in
            status.answer(message)
            stream.notice(message)
        }
        let recorder = MelodyRecorder(clock: parts.engine, microphone: mic, scheduler: parts.scheduler)
        let takes = TakeFlow(recorder: recorder, session: session, hud: hud, status: status, stream: stream,
                             scheduler: parts.scheduler)
        self.takes = takes
        takes.onPitch = { [tunnel = playback.tunnel] in tunnel.sing($0) }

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
        // Before anything is saved: songs that can't be read are never written over.
        if let problem = library.check() {
            songsProblem = problem
            stream.notice(problem)
        }
        // Pick up where the last run left off: the song that was open is kept, so this only opens it again.
        if let resumed = document.resume() {
            resumeText = "Picks up where you left off: \(resumed.name) · \(describeSaved(resumed, now: Date()))."
        }
        showListenState()
    }

    private func connect() {
        session.subscribe { [weak self] in self?.sync(soundToo: $0 != .point) }
        takes.routeSpeech = { [weak self] in self?.speech.setRoute($0) }
        takes.onEnd = { [weak self] in self?.showListenState() }
        takes.onSinging = { [weak self] in self?.playback.hold($0) }
        tapButton.onTempo = { [session] in session.setTempo($0) }
        tapButton.onRunEnd = { [weak self] run in
            guard let self else { return }
            stream.log("tempo.tap", StreamField("bpm", .number(session.song.bpm)), StreamField("taps", .number(run.taps)))
            status.answer("\(numberText(session.song.bpm)) BPM")
        }
        playback.engine.onDeviceChange = { [weak self] in self?.outputChanged($0) }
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
        stream.restartClock()
        startSound()
        speech.enable()
        // Open the mic now, not at the first recording, so the meter shows whether it hears you before you sing.
        Task { try? await mic.open() } // the meter says when it can't, and why
        sync()
        showListenState()
        stream.log("session.start", StreamField("hint", "talk to start: 'we want some disco chords'"))
        tick()
    }

    private func startSound() {
        do { try playback.engine.start() } catch { soundLost(error) }
    }

    /// The music carries on through another output, or can't. A take can't carry on: the bars it's counting may
    /// be on a clock that's gone.
    private func outputChanged(_ error: (any Error)?) {
        if let error { return soundLost(error) }
        guard cancelTake() else { return }
        status.answer("The sound output changed, so the take was dropped")
        stream.notice("The sound output changed, so the take was dropped. Press R to sing it again.")
    }

    /// The sound didn't start, or stopped and wouldn't start again.
    private func soundLost(_ error: any Error) {
        Logger.studio.error("No sound: \(String(describing: error), privacy: .public)")
        takes.cancel() // with no sound there's no beat to finish it on
        status.answer("No sound: couldn't open the output")
        stream.notice("Couldn't start the sound (\(error.localizedDescription)). Press P to try again.")
    }

    /// Keeps the stream's clock moving.
    private func tick() {
        stream.showSession(session.song, section: strip.sectionText)
        _ = scheduler.schedule(after: .seconds(1)) { [weak self] in self?.tick() }
    }

    /// Everything that shows or plays the session catches up with it. Before Start nothing is shown or playing
    /// yet (a resumed song loads then); start() syncs once the sound is up.
    /// `soundToo` false: only what is pointed at changed, so what's playing is left alone.
    private func sync(soundToo: Bool = true) {
        guard isStarted else { return }
        let song = session.heard
        if soundToo { playback.update(song, takes: session.takes) }
        tapButton.showTempo(song.bpm)
        isPlaying = song.playing
        let (part, section) = (session.pointed?.part, session.pointed?.section)
        chips.show(song, pointed: part)
        strip.show(song, pointed: section)
        playback.tunnel.point(at: part)
        stream.showSession(song, section: strip.sectionText)
        let hints = youCouldSay(session.song, it: session.itTrackId, pointed: session.pointed, isTrying: session.trying != nil)
        if hints != self.hints { self.hints = hints }
        let about = part ?? section.flatMap { strip.map.parts.indices.contains($0) ? strip.map.parts[$0].label : nil }
        if about != pointedName { pointedName = about }
        paceTrying()
    }

    // MARK: Trying a few

    /// While a few versions are being tried, the next comes in at a top of the loop, a pass after this one.
    /// Asked for half a bar ahead, so that the bar line it lands on is that one.
    private func paceTrying() {
        trying.show(session.trying)
        let turn = session.song.playing ? session.trying?.turn : nil
        // Timed once, when a version comes in: something said meanwhile doesn't start its pass again.
        guard turn != pacedTurn else { return }
        nextTry?.cancel()
        nextTry = nil
        pacedTurn = turn
        guard turn != nil else { return }
        let now = playback.engine.currentStep
        let top = Audition.nextTurn(after: now, loopBars: session.song.loopBars)
        let seconds = Double(top - stepsPerBar / 2 - now) * 60 / session.song.bpm / 4
        nextTry = scheduler.schedule(after: .seconds(seconds)) { [weak self] in
            guard let self else { return }
            session.hearNext()
            if let trying = session.trying { status.answer("\(trying.playing + 1) of \(trying.audition.options.count): \(trying.audition.options[trying.playing].name)") }
        }
    }

    /// One of the versions was clicked: that one is kept.
    public func keepTried(_ place: Int) {
        guard let name = session.keep(place) else { return }
        stream.log("try.keep", StreamField("kept", .string(name)))
        status.answer("Kept: \(name)")
    }

    /// "None" was clicked: the song as it was.
    public func keepNoneTried() {
        guard session.keepNone() else { return }
        stream.log("try.none")
        status.answer("Back to how it was")
    }

    private func showListenState() {
        if !takes.isSinging { status.show(listenState, started: isStarted) }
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
        let entry = stream.log("voice.prompt", StreamField("transcript", .string(text)), StreamField("intent", .raw("…")))
        status.set("THINKING", .thinking)
        let turn = await producer.say(text)
        if let problem = turn.interpretation.problem { Logger.studio.warning("Claude: \(problem, privacy: .public)") }
        for note in turn.interpretation.notes { Logger.studio.warning("Claude's answer, left out: \(note, privacy: .public)") }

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
        // Not under someone singing: the take is counting bars from where the song was.
        if applied.fromTheTop, !takes.isSinging { playback.playFromTheTop() }
        status.answer(turn.answer, changes: turn.changes)
        if let request = turn.record { record(request) } else { showListenState() }
        if turn.exports { export() }
    }

    /// Starts writing the song, as it is now, as an audio file in the exports folder; says where it went when
    /// it's done. The song keeps playing and sentences keep being heard: the file is rendered on its own engine,
    /// a little at a time. One file at a time.
    public func export() {
        guard exporting == nil else { return status.answer("Still making the last file") }
        guard let folder = exportsFolder else { return status.answer("There's nowhere set up to put the file") }
        exporting = Task {
            await export(into: folder)
            exporting = nil
        }
    }

    private func export(into folder: URL) async {
        let (song, takes, name, generation) = (session.song, session.takes, document.name, session.generation)
        stream.log("export.start", StreamField("name", .string(name)))
        do {
            let url = try await SongExport.export(song, takes: takes, named: name, into: folder, library: playback.engine.library)
            stream.log("export.done", StreamField("file", .string(url.lastPathComponent)), StreamField("seconds", .number(SongRender.length(of: song))))
            lastExport = url
            // Said even if another song was opened meanwhile: the file is of the song it was asked for.
            status.answer("Saved “\(url.lastPathComponent)” in \(folder.lastPathComponent)\(session.generation == generation ? "" : " (the song you had open)")")
            onExport?(url)
        } catch {
            Logger.studio.error("export: \(String(describing: error), privacy: .public)")
            stream.log("export.failed", StreamField("why", .string(String(describing: error))))
            status.answer(error as? SongExport.Failure == .nothingToExport ? "There's nothing to export yet" : "The file couldn't be made")
        }
    }

    private func record(_ request: RecordRequest) {
        guard playback.isRunning else {
            status.answer("No sound, so there's no beat to sing to")
            return showListenState()
        }
        takes.record(request)
    }

    /// R: record a lead line, as if it had been asked for out loud.
    public func sing() {
        if isStarted, !takes.isSinging { say("I want to put in a lead line, I'll sing it to you") }
    }

    /// Escape: drops the take being sung. False if there was none.
    @discardableResult
    public func cancelTake() -> Bool {
        guard takes.isSinging else { return false }
        takes.cancel()
        return true
    }

    // MARK: Songs

    private func save(as name: String) -> SongOutcome { logged(producer.songs.save(as: name)) }

    private func open(_ id: String) -> SongOutcome { switched(producer.songs.open(id: id)) }

    @discardableResult
    public func startNewSong() -> SongOutcome { switched(producer.songs.startNew()) }

    private func switched(_ outcome: SongOutcome) -> SongOutcome {
        if outcome.event != nil { resumeText = nil }
        if let answer = outcome.answer { status.answer(answer) }
        return logged(outcome)
    }

    private func logged(_ outcome: SongOutcome) -> SongOutcome {
        if let event = outcome.event { log(event) }
        return outcome
    }

    private func log(_ event: SongEvent) {
        guard isStarted else { return }
        // Another song with sections is heard from its start, not from where the last one had got to.
        // (No take can be under way: switching songs drops it first, in the document's onSwitch.)
        if case .opened = event, session.song.form != nil { playback.playFromTheTop() }
        let (action, name) = switch event {
        case .saved(let name): ("session.save", name)
        case .opened(let name): ("session.open", name)
        case .started(let name): ("session.new", name)
        }
        stream.log(action, StreamField("name", .string(name)))
    }

    /// Saves now, if anything changed: before quitting, and whenever the app goes to the background. Returns what to
    /// say if the song couldn't be saved.
    @discardableResult
    public func saveNow() -> String? {
        guard case .failed(let error) = document.flush() else { return nil }
        return document.unsaved(error)
    }

    // MARK: Controls

    public func togglePlaying() {
        guard isStarted else { return }
        if !playback.isRunning {
            startSound()
            // P asked for the sound back. It only starts the song too when that was paused.
            if !playback.isRunning || session.song.playing { return }
        }
        session.togglePlaying()
    }

    /// Jumps to the top of a bar along the song strip. Not under someone singing: the take is counting bars
    /// from where the song was.
    public func scrub(toBar bar: Int) {
        guard isStarted, !takes.isSinging else { return }
        strip.jump(toBar: bar)
        stream.showSession(session.song, section: strip.sectionText)
    }

    /// A part's lane was clicked: it is what "it" means from now on. Clicked again, it's let go.
    public func point(atPart id: String) {
        if session.pointed == .part(id) { letGo() } else { point(at: .part(id), called: id) }
    }

    /// A section was clicked on the strip: "drop the bass" and "loop this" mean there, until it's let go. A click
    /// on the strip is also how to jump, so one on the section already pointed at changes nothing. A loop's chords
    /// can't be pointed at.
    public func point(atBar bar: Int) {
        guard strip.map.isSong else { return }
        let part = strip.map.part(atBar: Double(bar))
        point(at: .section(part.id), called: part.label)
    }

    /// Stops pointing: sentences are about the whole song again.
    public func letGo() {
        guard let name = pointedName, session.point(at: nil) == nil else { return }
        stream.log("point.clear", StreamField("at", .string(name)))
        status.answer("No longer pointing at the \(name)")
    }

    private func point(at target: Pointed, called name: String) {
        guard isStarted, !takes.isSinging, session.pointed != target, session.point(at: target) == target else { return }
        stream.log("point.at", StreamField("at", .string(name)))
        status.answer("Pointing at the \(name): what you say next is about it")
    }

    /// A chip was clicked: that track goes quiet, or comes back.
    public func toggleTrack(_ id: String) {
        guard let muted = session.toggleTrack(id) else { return }
        stream.log(muted ? "track.mute" : "track.unmute", StreamField("track", .string(id)))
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
        guard isStarted else { return }
        if lineUp.isOn { lineUp.tap(at: time) } else { tapButton.tap(at: time) }
    }

    /// Hides the panels or brings them back. Hidden is the stage look: nothing written on the tunnel either.
    public func toggleOverlays() {
        hidesOverlays.toggle()
        playback.tunnel.setLook(hidesOverlays ? .stage : .studio)
    }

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
