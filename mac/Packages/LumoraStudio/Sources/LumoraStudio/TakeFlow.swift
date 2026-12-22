// A sung take from the count-in to its words (recordTake and finishTake in src/main.ts): count in, record the
// melody, turn it into a take, then catch the words, which speech recognition finishes a beat or two late.
import LumoraCore
import LumoraInput

@MainActor
final class TakeFlow {
    /// How long to keep catching sung words after the last note.
    static let wordsLag: Duration = .milliseconds(2500)
    static let hudLinger: Duration = .milliseconds(1500)

    private let recorder: MelodyRecorder
    private let session: Session
    private let hud: NoteHud
    private let status: StatusLine
    private let stream: StreamLog
    private let scheduler: Scheduler
    private let stopwatch: Stopwatch
    /// Sends what's heard to the lyrics while a take is sung, then back to commands.
    var routeSpeech: (Route) -> Void = { _ in }
    /// The take is over, however it ended.
    var onEnd: () -> Void = {}

    private var words: [String] = []
    private var hiding: ScheduledWork?

    init(recorder: MelodyRecorder, session: Session, hud: NoteHud, status: StatusLine, stream: StreamLog, scheduler: Scheduler,
         stopwatch: Stopwatch) {
        self.recorder = recorder
        self.session = session
        self.hud = hud
        self.status = status
        self.stream = stream
        self.scheduler = scheduler
        self.stopwatch = stopwatch
    }

    var isRecording: Bool { recorder.isRecording }

    func cancel() { recorder.cancel() }

    /// Words heard while the take is sung.
    func hear(_ text: String) { words.append(text) }

    /// Whatever happens, the display and the speech routing are put back.
    func record(_ request: RecordRequest) async {
        guard !isRecording else { return }
        words = []
        routeSpeech(.lyrics)
        hiding?.cancel() // the last take's
        hud.show()
        hud.setPhase("COUNT-IN")
        status.answer("Sing on the next bar")
        stream.push(StreamField("t", stopwatch.stamp), StreamField("event", "vocal.record_topline"),
                    StreamField("track", .string(request.trackId)), StreamField("bars", .number(request.bars)))
        var melody: RecordedMelody?
        do {
            melody = try await recorder.record(bars: request.bars, progress: self)
            if let melody { await finish(melody, trackId: request.trackId) }
        } catch {
            status.answer("\(error)")
            stream.notice("\(error)")
        }
        hiding = scheduler.schedule(after: melody == nil ? .zero : Self.hudLinger) { [hud] in hud.hide() }
        routeSpeech(.command)
        onEnd()
    }

    /// Keeps the melody as a take on its track, then adds the words that arrive in the next moments.
    func finish(_ melody: RecordedMelody, trackId: String) async {
        let handle = session.addTake(melody, trackId: trackId)
        logNotes(handle.take, trackId: trackId)
        let count = handle.take.notes.count
        status.answer(count > 0 ? "Got \(count) notes" : "Didn't catch a melody. Try again, a bit louder?")

        await scheduler.wait(Self.wordsLag)
        let lyrics = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lyrics.isEmpty else { return }
        session.setLyrics(handle, lyrics)
        stream.push(StreamField("event", "vocal.lyrics"), StreamField("take", .string(handle.take.id)), StreamField("lyrics", .string(lyrics)))
    }

    private func logNotes(_ take: MelodyTake, trackId: String) {
        let stepSeconds = 60 / session.song.bpm / 4
        let shown = take.notes.prefix(10)
        let id = stream.push(
            StreamField("t", stopwatch.stamp), StreamField("event", "vocal.transcribe_notes"),
            StreamField("track", .string(trackId)), StreamField("take", .string(take.id)),
            StreamField("notes", .list(shown.map { note in
                let seconds = Double(note.len) * stepSeconds
                return .object([
                    StreamField("note", .string(midiName(note.midi))),
                    StreamField("dur", .raw("\(fixed(seconds, 2))s (\(Int((seconds * 1000).rounded()))ms)")),
                    StreamField("beat", .string(beatLabel(note.len))),
                    StreamField("hz", .number((midiToHz(Double(note.midi)) * 10).rounded() / 10)),
                ])
            }))
        )
        if take.notes.count > shown.count { stream.fill(id, StreamField("more", .number(take.notes.count - shown.count))) }
    }
}

extension TakeFlow: RecordProgress {
    func onCountIn(_ beatsLeft: Int) {
        status.set("SING IN \(beatsLeft)", .recording)
        hud.setPhase("IN \(beatsLeft)")
    }

    func onRecording(barsDone: Int, bars: Int, seconds: Double, totalSeconds: Double) {
        status.set("RECORDING \(min(barsDone + 1, bars))/\(bars)", .recording)
        hud.setPhase("LIVE \(fixed(seconds, 1))s / \(fixed(totalSeconds, 1))s")
    }

    func onLive(_ reading: LiveReading?) { hud.update(reading) }
}

extension Scheduler {
    func wait(_ delay: Duration) async {
        await withCheckedContinuation { done in _ = schedule(after: delay) { done.resume() } }
    }
}
