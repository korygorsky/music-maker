// A sung take from the count-in to its words (recordTake and finishTake in src/main.ts): count in, record the
// melody, turn it into a take, then catch the words, which speech recognition finishes a beat or two late.
import LumoraCore
import LumoraInput

@MainActor
final class TakeFlow {
    /// How long phrases that begin after the last note still count as sung.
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
    /// Someone is singing against the song as it stands (true), or no longer is (false): from a take being
    /// asked for until its notes are about to be kept, or until it ends without any.
    var onSinging: (Bool) -> Void = { _ in }
    /// Told the pitch being sung, as a MIDI note with its fraction, and nil when it stops: for the tunnel's trail.
    var onPitch: (Double?) -> Void = { _ in }

    /// One take, from being asked for to its last words.
    private final class Take {
        let number: Int
        var task: Task<Void, Never>?
        var words: [String] = []
        /// Set once its notes are kept; from then on it's only waiting for words.
        var kept: TakeHandle?
        /// Its words' entry in the stream.
        var entry: Int?

        init(number: Int) { self.number = number }
    }

    private var current: Take?
    /// The last take kept. A phrase sung for it can still be finishing after it's over, or while the next is sung.
    private var previous: Take?
    private var count = 0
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

    /// Words sung for a take. They're lost if it was dropped.
    func hear(_ text: String, take number: Int) {
        guard let take = [current, previous].compactMap({ $0 }).first(where: { $0.number == number }) else { return }
        take.words.append(text)
        keepWords(take)
    }

    /// Starts a take. One still catching its last words makes way; they still find it.
    func record(_ request: RecordRequest) {
        guard !isSinging else { return }
        if let current { previous = current }
        count += 1
        let take = Take(number: count)
        current = take
        onSinging(true)
        routeSpeech(.lyrics(take: count))
        hiding?.cancel() // the last take's
        hud.show()
        hud.setPhase("COUNT-IN")
        status.answer("Sing on the next bar")
        stream.log("vocal.record_topline", StreamField("track", .string(request.trackId)), StreamField("bars", .number(request.bars)))
        take.task = Task { await sing(take, request) }
    }

    /// Ends the take wherever it has got to, even with the mic still opening. Notes already kept stay kept, and
    /// still get their words.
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
        if let current, current.kept != nil { previous = current }
        current = nil
        onSinging(false)
        hiding = scheduler.schedule(after: delay) { [hud] in hud.hide() }
        routeSpeech(.command)
        onEnd()
    }

    /// Keeps the melody as a take on its track. The rest of its words arrive in the next moments.
    private func keep(_ melody: RecordedMelody, _ take: Take, trackId: String) {
        // The singing is over: the take, and anything that waited for it, can come in on the next bar line.
        onSinging(false)
        let handle = session.addTake(melody, trackId: trackId)
        take.kept = handle
        logNotes(handle.take, trackId: trackId)
        keepWords(take)
        let count = handle.take.notes.count
        status.answer(count > 0 ? "Got \(count) notes" : "Didn't catch a melody. Try again, a bit louder?")
    }

    /// Gives a kept take the words heard so far, as soon as there are any, so nothing that ends it can lose them.
    /// The session refuses them once another song is open.
    private func keepWords(_ take: Take) {
        let lyrics = take.words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lyrics.isEmpty, let kept = take.kept, let updated = session.setLyrics(kept, lyrics) else { return }
        take.kept = updated
        let field = StreamField("lyrics", .string(lyrics))
        if let entry = take.entry { return stream.fill(entry, field) }
        take.entry = stream.push(StreamField("event", "vocal.lyrics"), StreamField("take", .string(kept.take.id)), field)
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

    func onLive(_ reading: LiveReading?) {
        hud.update(reading)
        onPitch(reading.map { Double($0.midi) + Double($0.cents) / 100 })
    }
}

extension Scheduler {
    func wait(_ delay: Duration) async {
        await withCheckedContinuation { done in _ = schedule(after: delay) { done.resume() } }
    }
}
