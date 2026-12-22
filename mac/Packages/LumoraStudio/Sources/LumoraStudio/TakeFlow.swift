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
    /// Sends what's heard to the lyrics while a take is sung, then back to commands.
    var routeSpeech: (Route) -> Void = { _ in }
    /// The take is over, however it ended.
    var onEnd: () -> Void = {}

    /// One take, from being asked for to its last words.
    private final class Take {
        var task: Task<Void, Never>?
        var words: [String] = []
        /// Set once its notes are kept; from then on it's only waiting for words.
        var kept: TakeHandle?
    }

    private var current: Take?
    private var hiding: ScheduledWork?

    init(recorder: MelodyRecorder, session: Session, hud: NoteHud, status: StatusLine, stream: StreamLog, scheduler: Scheduler) {
        self.recorder = recorder
        self.session = session
        self.hud = hud
        self.status = status
        self.stream = stream
        self.scheduler = scheduler
    }

    /// From being asked for (the mic may still have to open) until the last note.
    var isSinging: Bool { current.map { $0.kept == nil } ?? false }

    /// Words heard while the take is sung.
    func hear(_ text: String) { current?.words.append(text) }

    /// Starts a take. One still catching its last words makes way, with the words it has.
    func record(_ request: RecordRequest) {
        guard !isSinging else { return }
        if let current { keepWords(current) }
        let take = Take()
        current = take
        routeSpeech(.lyrics)
        hiding?.cancel() // the last take's
        hud.show()
        hud.setPhase("COUNT-IN")
        status.answer("Sing on the next bar")
        stream.log("vocal.record_topline", StreamField("track", .string(request.trackId)), StreamField("bars", .number(request.bars)))
        take.task = Task { await sing(take, request) }
    }

    /// Ends the take wherever it has got to, even with the mic still opening. Notes already kept stay kept.
    func cancel() {
        guard let take = current else { return }
        take.task?.cancel()
        recorder.cancel()
        end(hudAfter: .zero)
    }

    /// Only the current take may touch the display and the speech routing: once it's cancelled, or another has
    /// begun, `current` is no longer `take` and it leaves everything alone.
    private func sing(_ take: Take, _ request: RecordRequest) async {
        do {
            let melody = try await recorder.record(bars: request.bars, progress: self)
            guard current === take else { return }
            guard let melody else { return end(hudAfter: .zero) }
            keep(melody, take, trackId: request.trackId)
            await scheduler.wait(Self.wordsLag)
            guard current === take else { return }
            keepWords(take)
            end(hudAfter: Self.hudLinger)
        } catch {
            guard current === take else { return }
            status.answer("\(error)")
            stream.notice("\(error)")
            end(hudAfter: .zero)
        }
    }

    /// Puts back what a take borrows: the display and the speech recognition.
    private func end(hudAfter delay: Duration) {
        current = nil
        hiding = scheduler.schedule(after: delay) { [hud] in hud.hide() }
        routeSpeech(.command)
        onEnd()
    }

    /// Keeps the melody as a take on its track. Its words arrive in the next moments.
    private func keep(_ melody: RecordedMelody, _ take: Take, trackId: String) {
        let handle = session.addTake(melody, trackId: trackId)
        take.kept = handle
        logNotes(handle.take, trackId: trackId)
        let count = handle.take.notes.count
        status.answer(count > 0 ? "Got \(count) notes" : "Didn't catch a melody. Try again, a bit louder?")
    }

    private func keepWords(_ take: Take) {
        let lyrics = take.words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let kept = take.kept, !lyrics.isEmpty else { return }
        session.setLyrics(kept, lyrics)
        stream.push(StreamField("event", "vocal.lyrics"), StreamField("take", .string(kept.take.id)), StreamField("lyrics", .string(lyrics)))
    }

    private func logNotes(_ take: MelodyTake, trackId: String) {
        let stepSeconds = 60 / session.song.bpm / 4
        let shown = take.notes.prefix(10)
        let id = stream.log("vocal.transcribe_notes", StreamField("track", .string(trackId)), StreamField("take", .string(take.id)),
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
