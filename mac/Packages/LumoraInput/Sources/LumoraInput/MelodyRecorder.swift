// Records a sung melody over the loop (src/input/recorder.ts): counts in to the next bar, tracks pitch for N bars,
// then quantizes what it heard into a take that lines up with the chords it was sung over.
//
// Bar timing comes from a `BarClock`, so the recorder follows whatever plays the music (LumoraAudio's engine in
// the app, a fake clock in tests). The part that decides what's heard when (`Take`) is pure, so a whole take can
// be run from an audio file without a mic or a clock.
import Foundation
import LumoraCore
import Synchronization

/// What the recorder needs from the music's clock. LumoraAudio's `AudioEngine` has all of it but
/// `singerLatency` and `clockTime(hostSeconds:)`, which the app must decide (see the README).
@MainActor
public protocol BarClock: AnyObject {
    /// Seconds on the clock the music is scheduled on.
    var now: Double { get }
    var bpm: Double { get }
    func barSeconds() -> Double
    /// The next bar line at least `minLead` seconds away, and its bar number.
    func nextBar(minLead: Double) -> (time: Double, bar: Int)
    /// Dips the music from `time` (the singer hears themself better); `false` brings it back.
    func duck(_ on: Bool, at time: Double?)
    /// How late the singer hears the music, plus the mic's own delay: they sing along to what they hear. The web
    /// app used the output latency the browser reported, plus 10 ms.
    var singerLatency: Double { get }
    /// A mic buffer's host time (`MicSamples.hostTime`) on this clock. For a clock that runs in step with the host
    /// clock, `now - (hostSeconds() - hostSeconds)`.
    func clockTime(hostSeconds: Double) -> Double
}

/// What the HUD shows while a note is held.
public struct LiveReading: Equatable, Sendable {
    public var midi: Int // rounded
    public var hz: Double
    public var cents: Int // how far off the nearest note
    public var level: Double // 0-1, for a meter
    public var noteSeconds: Double // how long the current note has been held
    public var beat: String // "1/8." etc.
}

/// Where a take is up to.
public enum TakeProgress: Equatable, Sendable {
    case countIn(beatsLeft: Int)
    case recording(barsDone: Int, bars: Int, seconds: Double, totalSeconds: Double)
}

/// One take, from the count-in to the quantized notes. Pure: frames in, progress and notes out.
public struct Take: Sendable {
    public let bars: Int
    public let startBar: Int
    /// Clock time of the first recorded bar line, and of the end.
    public let start: Double
    public let end: Double
    public let bpm: Double
    public let barSeconds: Double
    public let latency: Double
    private var segmenter = NoteSegmenter()

    public init(bars: Int, startBar: Int, start: Double, bpm: Double, barSeconds: Double, latency: Double) {
        self.bars = bars
        self.startBar = startBar
        self.start = start
        self.bpm = bpm
        self.barSeconds = barSeconds
        self.latency = latency
        end = start + Double(bars) * barSeconds
    }

    var beat: Double { barSeconds / 4 }
    var totalSteps: Int { bars * stepsPerBar }

    /// Hears one frame, timed when the mic heard it. Returns what the HUD should show (nil: not singing).
    public mutating func hear(_ frame: PitchFrame) -> LiveReading? {
        // The singer is `latency` behind the music they hear.
        let t = frame.time - latency
        if t >= start - 0.05, t <= end { _ = segmenter.push(PitchFrame(time: t, hz: frame.hz, level: frame.level)) }
        guard let hz = frame.hz else { return nil }
        let midi = hzToMidi(hz)
        let held = segmenter.current().map { t - $0.start } ?? 0
        return LiveReading(midi: jsRound(midi), hz: hz, cents: jsRound((midi - Double(jsRound(midi))) * 100),
                           level: levelMeter(frame.level), noteSeconds: held,
                           beat: beatLabel(max(1, jsRound(held / (60 / bpm / 4)))))
    }

    public func progress(at now: Double) -> TakeProgress {
        if now < start { return .countIn(beatsLeft: Int(((start - now) / beat).rounded(.up))) }
        return .recording(barsDone: min(bars, Int(((now - start) / barSeconds).rounded(.down))), bars: bars,
                          seconds: min(now, end) - start, totalSeconds: end - start)
    }

    /// True once everything sung in the take has had time to arrive.
    public func isOver(at now: Double) -> Bool { now > end + latency + 0.05 }

    /// The take's notes, on the grid.
    public mutating func finish() -> RecordedMelody {
        segmenter.flush(at: end)
        return RecordedMelody(bars: bars, startBar: startBar, notes: quantize(segmenter.notes, start: start, bpm: bpm, totalSteps: totalSteps))
    }
}

/// Hears about a take as it goes.
@MainActor
public protocol RecordProgress: AnyObject {
    func onCountIn(_ beatsLeft: Int)
    /// Called on every tick while recording, whether or not a note is heard.
    func onRecording(barsDone: Int, bars: Int, seconds: Double, totalSeconds: Double)
    func onLive(_ reading: LiveReading?)
}

public enum RecorderError: Error, Equatable, CustomStringConvertible {
    case muted
    case microphone(MicError)

    public var description: String {
        switch self {
        case .muted: "The mic is muted. Unmute it to sing."
        case let .microphone(error): "Microphone unavailable: \(error)"
        }
    }
}

@MainActor
public final class MelodyRecorder {
    private let clock: BarClock
    private let mic: Microphone
    private let scheduler: Scheduler
    private let tick: Duration
    private var take: Take?
    private var progress: RecordProgress?
    private var ticking: ScheduledWork?
    private var listening: MicSubscription?
    private var done: CheckedContinuation<RecordedMelody?, Never>?
    /// Counts takes, so frames still on their way from one that ended are never heard by the next.
    private var takeNumber = 0

    /// `scheduler` drives the progress ticks (every 12 ms, as the web app polled); tests pass a manual one.
    public init(clock: BarClock, microphone: Microphone, scheduler: Scheduler = MainActorScheduler(), tick: Duration = .milliseconds(12)) {
        self.clock = clock
        mic = microphone
        self.scheduler = scheduler
        self.tick = tick
    }

    public var isRecording: Bool { done != nil }

    /// Counts in to the next bar and records `bars` bars. Returns the melody, or nil if cancelled (by `cancel()`,
    /// by cancelling the calling task, or by muting the mic during the take). Throws if the mic is muted to begin
    /// with or won't open.
    public func record(bars: Int, progress: RecordProgress) async throws -> RecordedMelody? {
        guard !isRecording else { return nil }
        if mic.isMuted { throw RecorderError.muted }
        do {
            try await mic.open()
        } catch {
            throw RecorderError.microphone(error as? MicError ?? .failed(String(describing: error)))
        }
        // Another take started while the mic was opening, or the caller gave up.
        guard !isRecording, !Task.isCancelled else { return nil }

        let beat = clock.barSeconds() / 4
        let (start, startBar) = clock.nextBar(minLead: beat * 2.5)
        take = Take(bars: bars, startBar: startBar, start: start, bpm: clock.bpm, barSeconds: clock.barSeconds(), latency: clock.singerLatency)
        self.progress = progress
        // The music dips from the first sung bar (the count-in stays full so the beat is easy to hear).
        clock.duck(true, at: start)

        // Frames are worked out on the audio thread and heard here, in order.
        takeNumber += 1
        let number = takeNumber
        let frames = FrameSource()
        listening = mic.listen { [weak self] samples in
            let heard = frames.push(samples)
            guard !heard.isEmpty else { return }
            Task { @MainActor in self?.hear(heard, inTake: number) }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                self.done = done
                poll()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
    }

    public func cancel() {
        end(with: nil)
    }

    private func hear(_ frames: [PitchFrame], inTake number: Int) {
        guard number == takeNumber, var take else { return }
        for f in frames {
            progress?.onLive(take.hear(PitchFrame(time: clock.clockTime(hostSeconds: f.time), hz: f.hz, level: f.level)))
        }
        self.take = take
    }

    private func poll() {
        guard var take, let progress else { return }
        // A take can't go on without the mic (muted at any point, even while it was opening).
        if mic.isMuted { return end(with: nil) }
        let now = clock.now
        switch take.progress(at: now) {
        case let .countIn(beatsLeft): progress.onCountIn(beatsLeft)
        case let .recording(barsDone, bars, seconds, totalSeconds):
            progress.onRecording(barsDone: barsDone, bars: bars, seconds: seconds, totalSeconds: totalSeconds)
        }
        if take.isOver(at: now) { return end(with: take.finish()) }
        ticking = scheduler.schedule(after: tick) { [weak self] in self?.poll() }
    }

    private func end(with melody: RecordedMelody?) {
        guard let done else { return }
        ticking?.cancel()
        listening?.cancel()
        ticking = nil
        listening = nil
        take = nil
        self.done = nil
        clock.duck(false, at: nil)
        progress?.onLive(nil)
        progress = nil
        done.resume(returning: melody)
    }
}

/// The pitch tracker behind a lock, for the mic's audio thread: mic buffers in, frames timed on the host clock out.
/// Starts counting again when the input changes under it (another rate, or a gap where it was switched).
public final class FrameSource: Sendable {
    private struct State {
        var tracker: PitchTracker?
        /// When the next buffer should start, if the input carries on without a gap.
        var expected = 0.0
    }

    private let state = Mutex(State())

    public init() {}

    public func push(_ samples: MicSamples) -> [PitchFrame] {
        state.withLock { state in
            // The first buffer, or the input changed under the take (another rate, or a gap where it was switched
            // or reopened): start counting again from this buffer's time.
            if state.tracker?.sampleRate != samples.sampleRate || abs(samples.hostTime - state.expected) > 0.05 {
                state.tracker = PitchTracker(sampleRate: samples.sampleRate, origin: samples.hostTime)
            }
            state.expected = samples.hostTime + Double(samples.samples.count) / samples.sampleRate
            return state.tracker!.push(samples.samples)
        }
    }
}

