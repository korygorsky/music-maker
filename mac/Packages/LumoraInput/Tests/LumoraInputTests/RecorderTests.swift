// The melody recorder, fed from a sung phrase in a WAV file in place of a mic. (recorder.ts had no tests of its
// own; these check it against the pitch goldens and the web recorder's timing.)
import Foundation
import LumoraCore
import Testing
@testable import LumoraInput

/// Runs scheduled work when the test moves time on.
@MainActor
final class ManualScheduler: Scheduler {
    private var now = 0.0
    private var queue: [(at: Double, id: Int, work: @MainActor () -> Void)] = []
    private var next = 0

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        next += 1
        let id = next
        queue.append((now + seconds, id, work))
        return ScheduledWork { [weak self] in MainActor.assumeIsolated { self?.queue.removeAll { $0.id == id } } }
    }

    /// Runs everything due by `time` in order, each at its own time, so work it schedules counts from then.
    func advance(to time: Double) {
        while let i = queue.indices.filter({ queue[$0].at <= time }).min(by: { queue[$0].at < queue[$1].at }) {
            let item = queue.remove(at: i)
            now = item.at
            item.work()
        }
        now = time
    }
}

@MainActor
final class FakeClock: BarClock {
    var now = 0.0
    var bpm = 120.0
    var nextBarAt = (time: 1.0, bar: 4)
    var latency = 0.0
    var ducks: [(Bool, Double?)] = []
    var asked: [Double] = []

    func barSeconds() -> Double { 60 / bpm * 4 }
    func nextBar(minLead: Double) -> (time: Double, bar: Int) {
        asked.append(minLead)
        return nextBarAt
    }
    func duck(_ on: Bool, at time: Double?) { ducks.append((on, time)) }
    var singerLatency: Double { latency }
    func clockTime(hostSeconds: Double) -> Double { hostSeconds } // the test stamps buffers in clock time
}

@MainActor
final class ProgressLog: RecordProgress {
    var countIns: [Int] = []
    var recording: [Int] = []
    var live: [LiveReading?] = []

    func onCountIn(_ beatsLeft: Int) { if countIns.last != beatsLeft { countIns.append(beatsLeft) } }
    func onRecording(barsDone: Int, bars: Int, seconds: Double, totalSeconds: Double) {
        if recording.last != barsDone { recording.append(barsDone) }
    }
    func onLive(_ reading: LiveReading?) { live.append(reading) }
}

/// The sung phrase in pitch.json, and its take from the start of the file at 120 BPM.
private let phraseIndex = PitchGolden.shared.phrases.firstIndex { $0.file == "sung-phrase.wav" }!
private let phrase = PitchGolden.shared.phrases[phraseIndex]
private let takeIndex = phrase.takes.firstIndex { $0.start == 0 && $0.bpm == 120 }!

@Suite("Melody recorder", .saves(PitchGolden.file))
struct RecorderTests {
    /// The same golden value the pitch tests' phrase checks, reached through a `Take`.
    @Test func aTakeFromAFileMatchesTheGoldenQuantizer() throws {
        let audio = try AudioFileSamples(contentsOf: audioFixture("sung-phrase.wav"))
        var tracker = PitchTracker(sampleRate: audio.sampleRate)
        var take = Take(bars: 2, startBar: 0, start: 0, bpm: 120, barSeconds: 2, latency: 0)
        for f in tracker.push(audio.samples) { _ = take.hear(f) }
        let melody = take.finish()
        #expect(melody.bars == 2)
        PitchGolden.file.expect(
            same(melody.notes, phrase.takes[takeIndex].out),
            at: ["phrases", .index(phraseIndex), "takes", .index(takeIndex), "out"],
            recording: json(melody.notes),
            "\(melody.notes)"
        )
    }

    @Test func theSingerIsHeardLatencyLate() throws {
        // The same phrase, sung along to music that reached the singer 80 ms late: still on the grid.
        let audio = try AudioFileSamples(contentsOf: audioFixture("sung-phrase.wav"))
        var tracker = PitchTracker(sampleRate: audio.sampleRate, origin: 10.08)
        var take = Take(bars: 2, startBar: 5, start: 10, bpm: 120, barSeconds: 2, latency: 0.08)
        for f in tracker.push(audio.samples) { _ = take.hear(f) }
        // The take heard on time, with no latency to allow for.
        var onTime = Take(bars: 2, startBar: 0, start: 0, bpm: 120, barSeconds: 2, latency: 0)
        var onTimeTracker = PitchTracker(sampleRate: audio.sampleRate)
        for f in onTimeTracker.push(audio.samples) { _ = onTime.hear(f) }
        let expected = onTime.finish().notes
        #expect(!expected.isEmpty)
        #expect(take.finish().notes.map { [$0.step, $0.len, $0.midi] } == expected.map { [$0.step, $0.len, $0.midi] })
    }

    @Test func countsInByBeatAndThenByBar() {
        let take = Take(bars: 2, startBar: 0, start: 1, bpm: 120, barSeconds: 2, latency: 0)
        #expect(take.progress(at: 0) == .countIn(beatsLeft: 2))
        #expect(take.progress(at: 0.5) == .countIn(beatsLeft: 1))
        #expect(take.progress(at: 0.6) == .countIn(beatsLeft: 1))
        #expect(take.progress(at: 1) == .recording(barsDone: 0, bars: 2, seconds: 0, totalSeconds: 4))
        #expect(take.progress(at: 3.5) == .recording(barsDone: 1, bars: 2, seconds: 2.5, totalSeconds: 4))
        #expect(take.progress(at: 9) == .recording(barsDone: 2, bars: 2, seconds: 4, totalSeconds: 4))
        #expect(!take.isOver(at: 5.05))
        #expect(take.isOver(at: 5.051))
    }

    @Test func liveReadingsShowTheNoteHeldAndItsLength() {
        var take = Take(bars: 1, startBar: 0, start: 0, bpm: 120, barSeconds: 2, latency: 0)
        var last: LiveReading?
        for k in 0..<20 { last = take.hear(PitchFrame(time: Double(k) * 0.012, hz: 440 * pow(2, 0.2 / 12), level: 0.05)) }
        #expect(last?.midi == 69)
        #expect(last?.cents == 20)
        #expect(abs((last?.noteSeconds ?? 0) - 19 * 0.012) < 1e-9)
        #expect(last?.beat == "1/8") // 0.228 s at 120 BPM: about two 16ths
        #expect(take.hear(PitchFrame(time: 0.3, hz: nil, level: 0)) == nil)
    }
}

@MainActor
@Suite("Melody recorder, wired to a mic and a clock")
struct WiredRecorderTests {
    let driver = FakeMicDriver()
    let clock = FakeClock()
    let scheduler = ManualScheduler()
    let log = ProgressLog()

    func makeRecorder() -> (MelodyRecorder, Microphone) {
        let mic = Microphone(store: MemoryStore(), driver: driver)
        return (MelodyRecorder(clock: clock, microphone: mic, scheduler: scheduler), mic)
    }

    /// Plays the file into the fake mic in 10 ms buffers from clock time `from`, moving the clock along.
    func sing(_ samples: [Float], sampleRate: Double, from: Double, until: Double) async {
        let chunk = Int(sampleRate / 100)
        var at = 0
        var t = from
        while t < until {
            let piece = at < samples.count ? Array(samples[at..<min(samples.count, at + chunk)]) : [Float](repeating: 0, count: chunk)
            driver.opened.last?.send(piece, at: t)
            at += chunk
            t += Double(chunk) / sampleRate
            clock.now = t
            await settle()
            scheduler.advance(to: t)
        }
    }

    @Test func recordsATakeFromTheNextBar() async throws {
        let (recorder, _) = makeRecorder()
        let audio = try AudioFileSamples(contentsOf: audioFixture("sung-phrase.wav"))
        // The bar line falls a whole number of tracker hops (576 samples) after the first buffer, so the frames
        // read the phrase at the same places the golden's did.
        let countIn = 576 * 84
        let bar = Double(countIn) / 48000
        clock.nextBarAt = (bar, 4)
        let result = Task { try await recorder.record(bars: 2, progress: log) }
        await settle()
        #expect(recorder.isRecording)
        #expect(clock.asked == [1.25]) // two and a half beats' lead, as the web app asked
        #expect(clock.ducks.first?.0 == true && clock.ducks.first?.1 == bar)
        // Silence through the count-in, then the phrase from the bar line.
        await sing([Float](repeating: 0, count: countIn) + audio.samples, sampleRate: audio.sampleRate, from: 0, until: bar + 4.2)
        let melody = try #require(try await result.value)
        let golden = phrase.takes.first { $0.start == 0 && $0.bpm == 120 }!
        #expect(melody.startBar == 4)
        #expect(melody.notes.map { [$0.step, $0.len, $0.midi] } == golden.out.map { [$0.step, $0.len, $0.midi] })
        #expect(log.countIns == [3, 2, 1]) // 1.008 s at two beats a second
        #expect(log.recording == [0, 1, 2])
        #expect(log.live.contains { $0?.midi == 69 })
        #expect(log.live.last! == nil)
        #expect(clock.ducks.last?.0 == false)
        #expect(!recorder.isRecording)
    }

    @Test func refusesToStartMuted() async throws {
        let (recorder, mic) = makeRecorder()
        mic.setMuted(true)
        await #expect(throws: RecorderError.muted) { try await recorder.record(bars: 1, progress: log) }
    }

    @Test func saysWhyTheMicWontOpen() async throws {
        let (recorder, _) = makeRecorder()
        driver.allowed = false
        await #expect(throws: RecorderError.microphone(.denied)) { try await recorder.record(bars: 1, progress: log) }
    }

    @Test func mutingMidTakeEndsItWithNothing() async throws {
        let (recorder, mic) = makeRecorder()
        let result = Task { try await recorder.record(bars: 2, progress: log) }
        await settle()
        await sing([Float](repeating: 0, count: 4800), sampleRate: 48000, from: 0, until: 1.5)
        mic.setMuted(true)
        scheduler.advance(to: 1.6)
        #expect(try await result.value == nil)
        #expect(clock.ducks.last?.0 == false)
    }

    @Test func cancellingTheCallingTaskEndsTheTake() async throws {
        let (recorder, _) = makeRecorder()
        let result = Task { try await recorder.record(bars: 2, progress: log) }
        await settle()
        #expect(recorder.isRecording)
        result.cancel()
        #expect(try await result.value == nil)
        #expect(!recorder.isRecording)
    }

    @Test func framesFromAnEndedTakeNeverReachTheNext() async throws {
        let (recorder, _) = makeRecorder()
        let first = Task { try await recorder.record(bars: 1, progress: log) }
        await settle()
        // Sung into the first take, then it's cancelled before those frames are heard.
        driver.opened.last?.send((0..<4800).map { Float(sin(Double($0) * 2 * .pi * 440 / 48000) * 0.3) }, at: 1.5)
        recorder.cancel()
        _ = try await first.value
        let second = Task { try await recorder.record(bars: 1, progress: log) }
        log.live = []
        await settle()
        #expect(log.live.allSatisfy { $0 == nil })
        recorder.cancel()
        _ = try await second.value
    }

    @Test func cancelEndsTheTake() async throws {
        let (recorder, _) = makeRecorder()
        let result = Task { try await recorder.record(bars: 2, progress: log) }
        await settle()
        recorder.cancel()
        #expect(try await result.value == nil)
        #expect(!recorder.isRecording)
        // A second take can start after.
        let again = Task { try await recorder.record(bars: 1, progress: log) }
        await settle()
        #expect(recorder.isRecording)
        recorder.cancel()
        _ = try await again.value
    }
}
